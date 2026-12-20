import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../models/general_settings.dart';

/// Asks whether closing the last window should quit the app or minimize to
/// the tray, optionally remembering the choice.
class LastWindowCloseDialog extends StatefulWidget {
  const LastWindowCloseDialog({super.key});

  @override
  State<LastWindowCloseDialog> createState() => _LastWindowCloseDialogState();
}

class _LastWindowCloseDialogState extends State<LastWindowCloseDialog> {
  bool _dontAskAgain = false;

  void _choose(BuildContext context, CloseLastWindowAction action) {
    Navigator.of(
      context,
    ).pop(LastWindowCloseResult(action: action, dontAskAgain: _dontAskAgain));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.closeLastWindowTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.closeLastWindowMessage),
          const SizedBox(height: 8),
          CheckboxListTile(
            key: const Key('close-last-window-dont-ask'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _dontAskAgain,
            title: Text(l10n.closeLastWindowDontAskAgain),
            onChanged: (value) {
              setState(() => _dontAskAgain = value ?? false);
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('close-last-window-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        TextButton(
          key: const Key('close-last-window-minimize'),
          onPressed: () =>
              _choose(context, CloseLastWindowAction.minimizeToTray),
          child: Text(l10n.closeLastWindowActionMinimize),
        ),
        FilledButton(
          key: const Key('close-last-window-exit'),
          onPressed: () => _choose(context, CloseLastWindowAction.exit),
          child: Text(l10n.closeLastWindowActionExit),
        ),
      ],
    );
  }
}
