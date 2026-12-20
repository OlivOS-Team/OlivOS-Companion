import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/general_settings.dart';
import '../../state/general_settings_provider.dart';

class GeneralSettingsDialog extends ConsumerStatefulWidget {
  const GeneralSettingsDialog({super.key});

  @override
  ConsumerState<GeneralSettingsDialog> createState() =>
      _GeneralSettingsDialogState();
}

class _GeneralSettingsDialogState extends ConsumerState<GeneralSettingsDialog> {
  bool _loading = true;
  bool _saving = false;
  bool _launchAtStartup = false;
  bool _showInstanceAddress = false;
  String? _error;

  bool get _supportsAutostart =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final settings = await ref.read(generalSettingsProvider.future);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _launchAtStartup = settings.launchAtStartup;
        _showInstanceAddress = settings.showInstanceAddress;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = AppLocalizations.of(context)
            .generalSettingsLoadFailed('$error');
      });
    }
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_supportsAutostart) {
        await ref.read(autostartSetterProvider)(_launchAtStartup);
      }
      await ref
          .read(generalSettingsProvider.notifier)
          .save(
            GeneralSettings(
              launchAtStartup: _launchAtStartup,
              showInstanceAddress: _showInstanceAddress,
            ),
          );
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
      title: Text(l10n.generalSettingsTitle),
      content: SizedBox(
        width: 460,
        child: _loading
            ? const SizedBox(
                height: 100,
                child: Center(child: CircularProgressIndicator()),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_supportsAutostart) ...[
                    _section(
                      theme: theme,
                      title: l10n.generalStartupSection,
                      children: [
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          minTileHeight: 44,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          title: Text(l10n.launchAtStartupLabel),
                          subtitle: Text(l10n.launchAtStartupSubtitle),
                          value: _launchAtStartup,
                          onChanged: _saving
                              ? null
                              : (value) =>
                                    setState(() => _launchAtStartup = value),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],
                  _section(
                    theme: theme,
                    title: l10n.generalDisplaySection,
                    children: [
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        minTileHeight: 44,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        title: Text(l10n.showInstanceAddressLabel),
                        subtitle: Text(l10n.showInstanceAddressSubtitle),
                        value: _showInstanceAddress,
                        onChanged: _saving
                            ? null
                            : (value) =>
                                  setState(() => _showInstanceAddress = value),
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
            const SizedBox(height: 6),
            ...children,
          ],
        ),
      ),
    );
  }
}
