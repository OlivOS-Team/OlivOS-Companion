import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/keep_alive_service.dart';
import '../../l10n/app_localizations.dart';
import '../../models/keep_alive_state.dart';
import '../../state/theme_mode_provider.dart';

class KeepAliveDialog extends ConsumerStatefulWidget {
  const KeepAliveDialog({super.key, this.guidedPrompt = false});

  final bool guidedPrompt;

  @override
  ConsumerState<KeepAliveDialog> createState() => _KeepAliveDialogState();
}

class _KeepAliveDialogState extends ConsumerState<KeepAliveDialog>
    with WidgetsBindingObserver {
  KeepAliveState? _state;
  bool _requesting = false;
  bool _savingDontAsk = false;
  String? _error;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      final state = await ref.read(keepAliveServiceProvider).getState();
      if (!mounted) return;
      setState(() {
        _state = state;
        _error = null;
      });
      if (widget.guidedPrompt && !state.needsPrompt && mounted) {
        Navigator.of(context).maybePop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = AppLocalizations.of(context)
            .generalSettingsLoadFailed('$error');
      });
    }
  }

  Future<void> _openItem(String id) async {
    try {
      await ref.read(keepAliveServiceProvider).openItem(id);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = AppLocalizations.of(context).saveFailed('$error');
      });
      return;
    }
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) unawaited(_load());
    });
  }

  Future<void> _requestNotificationPermission() async {
    if (_requesting) return;
    setState(() {
      _requesting = true;
      _error = null;
    });
    try {
      await ref.read(keepAliveServiceProvider).requestNotificationPermission();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = AppLocalizations.of(context).saveFailed('$error');
        });
      }
    } finally {
      if (mounted) {
        setState(() => _requesting = false);
      }
    }
    if (mounted) await _load();
  }

  Future<void> _dontAsk() async {
    if (_savingDontAsk) return;
    setState(() {
      _savingDontAsk = true;
      _error = null;
    });
    try {
      await ref.read(settingsStoreProvider).saveKeepAliveDontAsk(true);
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _savingDontAsk = false;
        _error = AppLocalizations.of(context).saveFailed('$error');
      });
    }
  }

  String _subtitle(AppLocalizations l10n, KeepAliveFlag flag) {
    if (flag.on) return l10n.keepAliveOn;
    if (!flag.detectable) return l10n.keepAliveUndetectable;
    return l10n.keepAliveOffHint;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final state = _state;
    return AlertDialog(
      title: Text(l10n.keepAliveTitle),
      content: SizedBox(
        width: 460,
        child: state == null
            ? SizedBox(
                height: 120,
                child: Center(
                  child: _error == null
                      ? const CircularProgressIndicator()
                      : Text(_error!),
                ),
              )
            : ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.65,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.keepAliveDescription,
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      _section(
                        theme: theme,
                        children: [
                          _flagTile(
                            key: const Key('keep-alive-battery'),
                            title: l10n.keepAliveBattery,
                            flag: state.battery,
                            onTap: () => _openItem('battery'),
                          ),
                          _flagTile(
                            key: const Key('keep-alive-autostart'),
                            title: l10n.keepAliveAutostart,
                            flag: state.autostart,
                            onTap: () => _openItem('autostart'),
                          ),
                          _flagTile(
                            key: const Key('keep-alive-background'),
                            title: l10n.keepAliveBackground,
                            flag: state.background,
                            onTap: () => _openItem('background'),
                          ),
                          SwitchListTile(
                            key: const Key('keep-alive-notifications'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            minTileHeight: 44,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            title: Text(
                              l10n.keepAliveNotifications,
                              style: theme.textTheme.bodyMedium,
                            ),
                            subtitle: Text(
                              state.notifications.on
                                  ? l10n.keepAliveOn
                                  : l10n.keepAliveNotificationsOffHint,
                              style: theme.textTheme.bodySmall,
                            ),
                            value: state.notifications.on,
                            onChanged: state.notifications.on || _requesting
                                ? null
                                : (_) => _requestNotificationPermission(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        l10n.keepAliveLockHint,
                        style: theme.textTheme.bodySmall,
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
        if (widget.guidedPrompt)
          TextButton(
            key: const Key('keep-alive-dont-ask'),
            onPressed: _savingDontAsk ? null : _dontAsk,
            child: Text(l10n.keepAliveDontAsk),
          ),
        FilledButton(
          key: const Key('keep-alive-done'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.keepAliveDone),
        ),
      ],
    );
  }

  Widget _flagTile({
    required Key key,
    required String title,
    required KeepAliveFlag flag,
    required VoidCallback onTap,
  }) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SwitchListTile(
      key: key,
      dense: true,
      contentPadding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      minTileHeight: 44,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      title: Text(title, style: theme.textTheme.bodyMedium),
      subtitle: Text(_subtitle(l10n, flag), style: theme.textTheme.bodySmall),
      value: flag.on,
      onChanged: flag.on ? null : (_) => onTap(),
    );
  }

  Widget _section({required ThemeData theme, required List<Widget> children}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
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
          children: children,
        ),
      ),
    );
  }
}
