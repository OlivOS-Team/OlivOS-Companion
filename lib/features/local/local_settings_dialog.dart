import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/app_paths.dart';
import '../../core/platform_capabilities.dart';
import '../../l10n/app_localizations.dart';
import '../../models/local_storage_settings.dart';
import '../../state/directory_picker_provider.dart';
import '../../state/local_settings_provider.dart';
import '../../state/theme_mode_provider.dart';

class LocalSettingsDialog extends ConsumerStatefulWidget {
  const LocalSettingsDialog({super.key, this.androidRuntimeOverride});

  final bool? androidRuntimeOverride;

  @override
  ConsumerState<LocalSettingsDialog> createState() =>
      _LocalSettingsDialogState();
}

class _LocalSettingsDialogState extends ConsumerState<LocalSettingsDialog> {
  final _sourcesController = TextEditingController();
  final _instancesController = TextEditingController();
  final _runtimeController = TextEditingController();
  final _cacheController = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _defaultRoot;
  SourceChannel _sourceChannel = SourceChannel.stable;
  bool _autoCheckUpdates = true;
  bool _pickingDirectory = false;

  bool get _customizeDirectories => localDirectoryCustomizationSupported(
    androidRuntime: widget.androidRuntimeOverride,
  );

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
    super.dispose();
  }

  Future<void> _load() async {
    final store = ref.read(settingsStoreProvider);
    final localStorage = await store.loadLocalStorageSettings();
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
      _sourceChannel = localStorage.sourceChannel;
      _autoCheckUpdates = localStorage.autoCheckUpdates;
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

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(settingsStoreProvider)
          .saveLocalStorageSettings(
            LocalStorageSettings(
              sourcesDir: _storedDirectory(_sourcesController, 'sources'),
              instancesDir: _storedDirectory(_instancesController, 'instances'),
              runtimeDir: _storedDirectory(_runtimeController, 'runtimes'),
              cacheDir: _storedDirectory(_cacheController, 'cache'),
              sourceChannel: _sourceChannel,
              autoCheckUpdates: _autoCheckUpdates,
            ),
          );
      ref.invalidate(localStorageSettingsProvider);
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
                      if (_customizeDirectories)
                        _section(
                          theme: theme,
                          title: l10n.localPathsSection,
                          subtitle: _defaultRoot == null
                              ? null
                              : l10n.localDefaultRootHint(_defaultRoot!),
                          children: [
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
                        )
                      else
                        _section(
                          theme: theme,
                          title: l10n.localPathsSection,
                          children: [
                            Text(
                              _defaultRoot == null
                                  ? l10n.localRootDirectoryUnknown
                                  : l10n.localRootDirectoryHint(_defaultRoot!),
                              style: theme.textTheme.bodyMedium,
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
                              DropdownMenuItem(
                                value: SourceChannel.rolling,
                                child: Text(l10n.sourceChannelRolling),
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
