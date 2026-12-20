import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/app_paths.dart';
import '../../core/autostart_service.dart';
import '../../data/source_speed_test.dart';
import '../../l10n/app_localizations.dart';
import '../../models/local_storage_settings.dart';
import '../../models/network_settings.dart';
import '../../state/directory_picker_provider.dart';
import '../../state/local_settings_provider.dart';
import '../../state/theme_mode_provider.dart';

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
  final _pypiCustomController = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _defaultRoot;
  ProxyMode _proxyMode = ProxyMode.system;
  String _downloadSourceId = NetworkSettings.directSourceId;
  List<ProxyStation> _stations = builtinProxyStations;
  bool _autoFallback = true;
  String _pypiMirrorId = 'pypi';
  SourceChannel _sourceChannel = SourceChannel.stable;
  bool _autoCheckUpdates = true;
  bool _launchAtStartup = false;
  bool _speedTesting = false;
  bool _pickingDirectory = false;
  List<SourceSpeedTestResult>? _speedResults;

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
    _pypiCustomController.dispose();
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
    String pypiId = 'pypi';
    String pypiCustom = '';
    final pypiUrl = network.pypiIndexUrl.trim();
    if (pypiUrl.isNotEmpty) {
      final match = builtinPyPiMirrors
          .where((mirror) => mirror.url.isNotEmpty && mirror.url == pypiUrl)
          .toList();
      if (match.isNotEmpty) {
        pypiId = match.first.id;
      } else {
        pypiId = pypiCustomId;
        pypiCustom = pypiUrl;
      }
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _defaultRoot = defaultRoot;
      _sourcesController.text = _effectiveDirectory(
        localStorage.sourcesDir,
        _defaultDirectory(defaultRoot, 'sources'),
      );
      _instancesController.text = _effectiveDirectory(
        localStorage.instancesDir,
        _defaultDirectory(defaultRoot, 'instances'),
      );
      _runtimeController.text = _effectiveDirectory(
        localStorage.runtimeDir,
        _defaultDirectory(defaultRoot, 'runtimes'),
      );
      _cacheController.text = _effectiveDirectory(
        localStorage.cacheDir,
        _defaultDirectory(defaultRoot, 'cache'),
      );
      _proxyUrlController.text = network.proxyUrl;
      _bypassController.text = network.proxyBypass;
      _proxyMode = network.proxyMode;
      _downloadSourceId = network.downloadSourceId;
      _stations = List<ProxyStation>.of(network.proxyStations);
      _autoFallback = network.autoFallback;
      _pypiMirrorId = pypiId;
      _pypiCustomController.text = pypiCustom;
      _sourceChannel = localStorage.sourceChannel;
      _autoCheckUpdates = localStorage.autoCheckUpdates;
      _launchAtStartup = localStorage.launchAtStartup;
    });
  }

  String _defaultDirectory(String? root, String name) {
    if (root == null || root.isEmpty) return '';
    return p.join(root, name);
  }

  String _effectiveDirectory(String? override, String defaultPath) {
    final trimmed = override?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return defaultPath;
  }

  String? _storedDirectory(TextEditingController controller, String name) {
    final value = controller.text.trim();
    if (value.isEmpty) return null;
    final defaultPath = _defaultDirectory(_defaultRoot, name);
    if (defaultPath.isNotEmpty && p.equals(value, defaultPath)) return null;
    return value;
  }

  Future<void> _pickDirectory(TextEditingController controller) async {
    if (_saving || _pickingDirectory) return;
    _pickingDirectory = true;
    try {
      final selected = await ref
          .read(directoryPickerProvider)
          .call(initialDirectory: controller.text.trim());
      if (!mounted || selected == null || selected.trim().isEmpty) return;
      setState(() {
        controller.text = selected.trim();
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

  void _resetDirectory(TextEditingController controller, String defaultPath) {
    if (_saving || defaultPath.isEmpty) return;
    setState(() {
      controller.text = defaultPath;
    });
  }

  String _selectedPypiUrl() {
    if (_pypiMirrorId == pypiCustomId) {
      return _pypiCustomController.text.trim();
    }
    for (final mirror in builtinPyPiMirrors) {
      if (mirror.id == _pypiMirrorId) return mirror.url;
    }
    return '';
  }

  NetworkSettings _networkDraft() {
    return NetworkSettings(
      proxyMode: _proxyMode,
      proxyUrl: _proxyUrlController.text.trim(),
      proxyBypass: _bypassController.text.trim(),
      downloadSourceId: _downloadSourceId,
      proxyStations: _stations,
      autoFallback: _autoFallback,
      pypiIndexUrl: _selectedPypiUrl(),
    );
  }

  Future<void> _runSpeedTest() async {
    if (_speedTesting) return;
    setState(() {
      _speedTesting = true;
      _speedResults = null;
    });
    final results = await SourceSpeedTester().testAll(_networkDraft());
    if (!mounted) return;
    setState(() {
      _speedTesting = false;
      _speedResults = results;
    });
  }

  String? _fastestSourceId(List<SourceSpeedTestResult> results) {
    SourceSpeedTestResult? best;
    for (final result in results) {
      if (!result.success) continue;
      if (best == null) {
        best = result;
        continue;
      }
      final currentSpeed = result.bytesPerSecond ?? 0;
      final bestSpeed = best.bytesPerSecond ?? 0;
      if (currentSpeed > bestSpeed ||
          (currentSpeed == bestSpeed &&
              (result.latency ?? Duration.zero) <
                  (best.latency ?? Duration.zero))) {
        best = result;
      }
    }
    return best?.sourceId;
  }

  Widget _buildSpeedResults(
    AppLocalizations l10n,
    ThemeData theme,
    String? fastestId,
  ) {
    final results = _speedResults;
    if (results == null || results.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        for (final result in results)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              result.success ? Icons.speed : Icons.error_outline,
              size: 18,
              color: result.success
                  ? theme.colorScheme.primary
                  : theme.colorScheme.error,
            ),
            title: Row(
              children: [
                Flexible(child: Text(result.sourceName)),
                if (result.sourceId == fastestId) ...[
                  const SizedBox(width: 6),
                  Text(
                    l10n.speedTestFastest,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ],
            ),
            subtitle: Text(
              result.success
                  ? l10n.speedTestSummary(
                      result.latency?.inMilliseconds ?? 0,
                      (result.bytesPerSecond ?? 0) / 1024,
                    )
                  : l10n.speedTestUnavailable(result.error ?? ''),
              style: result.success
                  ? null
                  : theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
            ),
            trailing: result.success
                ? (_downloadSourceId == result.sourceId
                      ? Icon(
                          Icons.check,
                          size: 18,
                          color: theme.colorScheme.primary,
                        )
                      : TextButton(
                          onPressed: _saving || _speedTesting
                              ? null
                              : () => setState(
                                  () => _downloadSourceId = result.sourceId,
                                ),
                          child: Text(l10n.speedTestUse),
                        ))
                : null,
          ),
      ],
    );
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final pypiUrl = _selectedPypiUrl();
    if (_pypiMirrorId == pypiCustomId && pypiUrl.isNotEmpty) {
      final parsed = Uri.tryParse(pypiUrl);
      if (parsed == null || parsed.scheme != 'https' || parsed.host.isEmpty) {
        setState(() => _error = l10n.pypiMirrorInvalid);
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final store = ref.read(settingsStoreProvider);
      await store.saveLocalStorageSettings(
        LocalStorageSettings(
          sourcesDir: _storedDirectory(_sourcesController, 'sources'),
          instancesDir: _storedDirectory(_instancesController, 'instances'),
          runtimeDir: _storedDirectory(_runtimeController, 'runtimes'),
          cacheDir: _storedDirectory(_cacheController, 'cache'),
          sourceChannel: _sourceChannel,
          autoCheckUpdates: _autoCheckUpdates,
          launchAtStartup: _launchAtStartup,
        ),
      );
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
        await AutostartService.setEnabled(_launchAtStartup);
      }
      await store.saveNetworkSettings(
        NetworkSettings(
          proxyMode: _proxyMode,
          proxyUrl: _proxyUrlController.text.trim(),
          proxyBypass: _bypassController.text.trim(),
          downloadSourceId: _downloadSourceId,
          proxyStations: _stations,
          autoFallback: _autoFallback,
          pypiIndexUrl: pypiUrl,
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

  Future<void> _addStation() async {
    final station = await showDialog<ProxyStation>(
      context: context,
      builder: (_) => const _ProxyStationDialog(),
    );
    if (station == null || !mounted) return;
    setState(() {
      _stations = [..._stations, station];
      _downloadSourceId = station.id;
      _speedResults = null;
    });
  }

  void _removeStation(String id) {
    setState(() {
      _stations = _stations.where((station) => station.id != id).toList();
      if (_downloadSourceId == id) {
        _downloadSourceId = NetworkSettings.directSourceId;
      }
      _speedResults = null;
    });
  }

  void _toggleStation(String id, bool enabled) {
    setState(() {
      _stations = _stations
          .map(
            (station) =>
                station.id == id ? station.copyWith(enabled: enabled) : station,
          )
          .toList();
      if (!enabled && _downloadSourceId == id) {
        _downloadSourceId = NetworkSettings.directSourceId;
      }
      _speedResults = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final selectedSourceValid =
        _stations.any((station) => station.id == _downloadSourceId) ||
        _downloadSourceId == NetworkSettings.directSourceId;
    final maxContentHeight = MediaQuery.sizeOf(context).height * 0.72;
    return AlertDialog(
      title: Text(l10n.localSettingsTitle),
      content: SizedBox(
        width: 580,
        child: _loading
            ? const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              )
            : ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxContentHeight),
                child: SingleChildScrollView(
                  padding: EdgeInsets.zero,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _section(
                        theme: theme,
                        title: l10n.localPathsSection,
                        subtitle: _defaultRoot == null
                            ? null
                            : l10n.localDefaultRootHint(_defaultRoot!),
                        children: [
                          if (Platform.isWindows ||
                              Platform.isMacOS ||
                              Platform.isLinux) ...[
                            _switchTile(
                              title: l10n.launchAtStartupLabel,
                              value: _launchAtStartup,
                              onChanged: _saving
                                  ? null
                                  : (value) => setState(
                                      () => _launchAtStartup = value,
                                    ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          _pathField(
                            fieldKey: 'local-sources-dir',
                            controller: _sourcesController,
                            label: l10n.localSourcesDirLabel,
                            defaultPath: _defaultDirectory(
                              _defaultRoot,
                              'sources',
                            ),
                          ),
                          const SizedBox(height: 8),
                          _pathField(
                            fieldKey: 'local-instances-dir',
                            controller: _instancesController,
                            label: l10n.localInstancesDirLabel,
                            defaultPath: _defaultDirectory(
                              _defaultRoot,
                              'instances',
                            ),
                          ),
                          const SizedBox(height: 8),
                          _pathField(
                            fieldKey: 'local-runtime-dir',
                            controller: _runtimeController,
                            label: l10n.localRuntimeDirLabel,
                            defaultPath: _defaultDirectory(
                              _defaultRoot,
                              'runtimes',
                            ),
                          ),
                          const SizedBox(height: 8),
                          _pathField(
                            fieldKey: 'local-cache-dir',
                            controller: _cacheController,
                            label: l10n.localCacheDirLabel,
                            defaultPath: _defaultDirectory(
                              _defaultRoot,
                              'cache',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _section(
                        theme: theme,
                        title: l10n.pythonDownloadsSection,
                        subtitle: l10n.pypiMirrorHint,
                        children: [
                          DropdownButtonFormField<String>(
                            initialValue: _pypiMirrorId,
                            isExpanded: true,
                            style: theme.textTheme.bodyLarge,
                            decoration: InputDecoration(
                              labelText: l10n.pypiMirrorLabel,
                            ),
                            items: [
                              for (final mirror in builtinPyPiMirrors)
                                DropdownMenuItem(
                                  value: mirror.id,
                                  child: Text(mirror.name),
                                ),
                              DropdownMenuItem(
                                value: pypiCustomId,
                                child: Text(l10n.pypiMirrorCustom),
                              ),
                            ],
                            onChanged: _saving
                                ? null
                                : (value) {
                                    if (value != null) {
                                      setState(() => _pypiMirrorId = value);
                                    }
                                  },
                          ),
                          if (_pypiMirrorId == pypiCustomId) ...[
                            const SizedBox(height: 10),
                            TextField(
                              controller: _pypiCustomController,
                              decoration: InputDecoration(
                                labelText: l10n.pypiMirrorUrlLabel,
                                hintText: 'https://mirror.example/simple',
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 12),
                      _section(
                        theme: theme,
                        title: l10n.githubDownloadsSection,
                        subtitle: l10n.githubDownloadsHint,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  initialValue: selectedSourceValid
                                      ? _downloadSourceId
                                      : NetworkSettings.directSourceId,
                                  isExpanded: true,
                                  style: theme.textTheme.bodyLarge,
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
                                            setState(
                                              () => _downloadSourceId = value,
                                            );
                                          }
                                        },
                                ),
                              ),
                              const SizedBox(width: 10),
                              SizedBox(
                                height: 44,
                                child: OutlinedButton.icon(
                                  onPressed: _saving || _speedTesting
                                      ? null
                                      : _runSpeedTest,
                                  icon: _speedTesting
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.speed, size: 16),
                                  label: Text(
                                    _speedTesting
                                        ? l10n.speedTestRunning
                                        : l10n.speedTestAction,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          _buildSpeedResults(
                            l10n,
                            theme,
                            _fastestSourceId(_speedResults ?? const []),
                          ),
                          const SizedBox(height: 8),
                          _switchTile(
                            title: l10n.autoFallbackLabel,
                            value: _autoFallback,
                            onChanged: _saving
                                ? null
                                : (value) =>
                                      setState(() => _autoFallback = value),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.proxyStationsLabel,
                                  style: theme.textTheme.labelLarge,
                                ),
                              ),
                              TextButton.icon(
                                onPressed: _saving ? null : _addStation,
                                icon: const Icon(Icons.add, size: 16),
                                label: Text(l10n.addProxyStation),
                              ),
                            ],
                          ),
                          for (final station in _stations)
                            SwitchListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              title: Text(
                                station.name,
                                style: theme.textTheme.bodyMedium,
                              ),
                              subtitle: Text(
                                station.url,
                                style: theme.textTheme.bodySmall,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              value: station.enabled,
                              onChanged: _saving
                                  ? null
                                  : (value) =>
                                        _toggleStation(station.id, value),
                              secondary: station.id.startsWith('custom-')
                                  ? IconButton(
                                      tooltip: l10n.deleteProxyStation,
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 18,
                                      ),
                                      onPressed: _saving
                                          ? null
                                          : () => _removeStation(station.id),
                                    )
                                  : null,
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _section(
                        theme: theme,
                        title: l10n.sourceUpdateSection,
                        children: [
                          DropdownButtonFormField<SourceChannel>(
                            initialValue: _sourceChannel,
                            isExpanded: true,
                            style: theme.textTheme.bodyLarge,
                            decoration: InputDecoration(
                              labelText: l10n.sourceChannelLabel,
                            ),
                            items: [
                              DropdownMenuItem(
                                value: SourceChannel.stable,
                                child: Text(l10n.sourceChannelStable),
                              ),
                              DropdownMenuItem(
                                value: SourceChannel.beta,
                                child: Text(l10n.sourceChannelBeta),
                              ),
                            ],
                            onChanged: _saving
                                ? null
                                : (value) {
                                    if (value != null) {
                                      setState(() => _sourceChannel = value);
                                    }
                                  },
                          ),
                          const SizedBox(height: 8),
                          _switchTile(
                            title: l10n.autoCheckUpdatesLabel,
                            value: _autoCheckUpdates,
                            onChanged: _saving
                                ? null
                                : (value) =>
                                      setState(() => _autoCheckUpdates = value),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _section(
                        theme: theme,
                        title: l10n.proxySettingsSection,
                        children: [
                          DropdownButtonFormField<ProxyMode>(
                            initialValue: _proxyMode,
                            isExpanded: true,
                            style: theme.textTheme.bodyLarge,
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
                        ],
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 10),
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

  Widget _section({
    required ThemeData theme,
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.45,
        ),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(subtitle, style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _switchTile({
    required String title,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    final theme = Theme.of(context);
    return SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      minTileHeight: 44,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      title: Text(title, style: theme.textTheme.bodyMedium),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _pathField({
    required String fieldKey,
    required TextEditingController controller,
    required String label,
    required String defaultPath,
  }) {
    final l10n = AppLocalizations.of(context);
    final canReset =
        defaultPath.isNotEmpty &&
        !p.equals(controller.text.trim(), defaultPath);
    return TextField(
      key: Key(fieldKey),
      controller: controller,
      readOnly: true,
      onTap: _saving ? null : () => _pickDirectory(controller),
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canReset)
              IconButton(
                key: Key('$fieldKey-reset'),
                tooltip: l10n.resetToDefaultDirectory,
                icon: const Icon(Icons.restore, size: 18),
                onPressed: _saving
                    ? null
                    : () => _resetDirectory(controller, defaultPath),
              ),
            IconButton(
              key: Key('$fieldKey-pick'),
              tooltip: l10n.chooseDirectory,
              icon: const Icon(Icons.folder_open_outlined, size: 20),
              onPressed: _saving ? null : () => _pickDirectory(controller),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProxyStationDialog extends StatefulWidget {
  const _ProxyStationDialog();

  @override
  State<_ProxyStationDialog> createState() => _ProxyStationDialogState();
}

class _ProxyStationDialogState extends State<_ProxyStationDialog> {
  final _nameController = TextEditingController();
  final _urlController = TextEditingController();
  ProxyStationType _type = ProxyStationType.prefix;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  void _submit() {
    final l10n = AppLocalizations.of(context);
    final name = _nameController.text.trim();
    final rawUrl = _urlController.text.trim();
    final uri = Uri.tryParse(rawUrl);
    if (name.isEmpty ||
        rawUrl.isEmpty ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty) {
      setState(() => _error = l10n.proxyStationInvalid);
      return;
    }
    final normalized = rawUrl.endsWith('/') ? rawUrl : '$rawUrl/';
    Navigator.of(context).pop(
      ProxyStation(
        id: 'custom-${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        type: _type,
        url: normalized,
        priority: 50,
        enabled: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l10n.addProxyStation),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              decoration: InputDecoration(
                labelText: l10n.proxyStationNameLabel,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _urlController,
              decoration: InputDecoration(
                labelText: l10n.proxyStationUrlLabel,
                hintText: 'https://mirror.example/',
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<ProxyStationType>(
              initialValue: _type,
              isExpanded: true,
              style: theme.textTheme.bodyLarge,
              decoration: InputDecoration(
                labelText: l10n.proxyStationTypeLabel,
              ),
              items: [
                DropdownMenuItem(
                  value: ProxyStationType.prefix,
                  child: Text(l10n.proxyStationTypePrefix),
                ),
                DropdownMenuItem(
                  value: ProxyStationType.template,
                  child: Text(l10n.proxyStationTypeTemplate),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _type = value);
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
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(l10n.save)),
      ],
    );
  }
}
