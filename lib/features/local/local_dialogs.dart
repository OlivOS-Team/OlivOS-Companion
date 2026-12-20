import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform_capabilities.dart';
import '../../core/source_channel.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../state/local_instances_provider.dart';
import '../../state/theme_mode_provider.dart';

const _managedPythonVersions = ['3.11', '3.12', '3.13'];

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
      final store = ref.read(settingsStoreProvider);
      final network = await store.loadNetworkSettings();
      final localStorage = await store.loadLocalStorageSettings();
      var tags = await ref
          .read(sourceRepositoryProvider)
          .listTags(network: network);
      if (usesAndroidLocalRuntime) {
        tags = tags
            .where((tag) => androidVerifiedTags.contains(tag.name))
            .toList();
      }
      if (!mounted) return;
      final preferred = preferredTagForChannel(
        tags,
        localStorage.sourceChannel,
      );
      setState(() {
        _tags = tags;
        _loadingTags = false;
        _selectedTag =
            _selectedTag ??
            preferred?.name ??
            (tags.isNotEmpty ? tags.first.name : null);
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
              if (usesAndroidLocalRuntime)
                Text(
                  l10n.androidBuiltInPython,
                  style: theme.textTheme.bodySmall,
                )
              else ...[
                DropdownButtonFormField<String>(
                  initialValue: _managedPython,
                  isExpanded: true,
                  style: theme.textTheme.bodyLarge,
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
      isExpanded: true,
      style: Theme.of(context).textTheme.bodyLarge,
      decoration: InputDecoration(labelText: l10n.localTagLabel),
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
      onChanged: _creating
          ? null
          : (value) => setState(() => _selectedTag = value),
    );
  }
}
