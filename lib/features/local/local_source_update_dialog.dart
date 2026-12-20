import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/source_channel.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../models/local_storage_settings.dart';
import '../../state/local_instances_provider.dart';
import '../../state/theme_mode_provider.dart';

class LocalSourceUpdateDialog extends ConsumerStatefulWidget {
  const LocalSourceUpdateDialog({super.key, required this.profile});

  final InstanceProfile profile;

  @override
  ConsumerState<LocalSourceUpdateDialog> createState() =>
      _LocalSourceUpdateDialogState();
}

class _LocalSourceUpdateDialogState
    extends ConsumerState<LocalSourceUpdateDialog> {
  List<SourceTagInfo> _tags = const [];
  SourceChannel _channel = SourceChannel.stable;
  bool _loading = true;
  bool _updating = false;
  String? _error;
  String? _progress;
  String? _selectedTag;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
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
    setState(() {
      _updating = true;
      _error = null;
      _progress = l10n.localUpdateSourceAction;
    });
    try {
      await ref
          .read(localInstanceStatesProvider.notifier)
          .updateSource(
            profile: widget.profile,
            tag: tag,
            onProgress: (message) {
              if (mounted) setState(() => _progress = message);
            },
          );
      if (mounted) Navigator.of(context).pop(tag);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updating = false;
        _error = l10n.localUpdateFailed('$error');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final currentTag = widget.profile.local?.tag ?? '';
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
                    Text(
                      l10n.localUpdateSourceDescription,
                      style: theme.textTheme.bodySmall,
                    ),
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
                    const SizedBox(height: 4),
                    Text(
                      l10n.localUpdateTagsHint,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    if (_tags.isEmpty && _error == null)
                      Text(l10n.localUpdateNoTags)
                    else if (_tags.isNotEmpty)
                      DropdownButtonFormField<String>(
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
                    if (_updating && _progress != null) ...[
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
                            child: Text(
                              _progress!,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ],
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
          onPressed: _updating ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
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
