import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../data/local_bootstrap.dart';
import '../../l10n/app_localizations.dart';

/// Prompts for a new WebUI password before resetting local credentials.
class LocalResetCredentialsDialog extends StatefulWidget {
  const LocalResetCredentialsDialog({super.key, this.initialPassword});

  final String? initialPassword;

  @override
  State<LocalResetCredentialsDialog> createState() =>
      _LocalResetCredentialsDialogState();
}

class _LocalResetCredentialsDialogState
    extends State<LocalResetCredentialsDialog> {
  late final TextEditingController _controller;
  bool _obscure = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: widget.initialPassword ?? LocalBootstrap.generatePassword(),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _regenerate() {
    final next = LocalBootstrap.generatePassword();
    _controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    setState(() => _error = null);
  }

  void _submit() {
    final l10n = AppLocalizations.of(context);
    final value = _controller.text;
    String? error;
    if (value.isEmpty) {
      error = l10n.localResetCredentialsPasswordEmpty;
    } else if (value.runes.length < 8) {
      error = l10n.localResetCredentialsPasswordTooShort;
    } else if (utf8.encode(value).length > 1024) {
      error = l10n.localResetCredentialsPasswordTooLong;
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.localResetCredentialsInputTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('local-reset-credentials-password-input'),
              controller: _controller,
              autofocus: true,
              obscureText: _obscure,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: l10n.localResetCredentialsPasswordLabel,
                helperText: l10n.localResetCredentialsPasswordHint,
                errorText: _error,
                suffixIcon: IconButton(
                  key: const Key('local-reset-credentials-password-visibility'),
                  tooltip: l10n.localResetCredentialsPasswordLabel,
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const Key('local-reset-credentials-regenerate'),
                onPressed: _regenerate,
                child: Text(l10n.localResetCredentialsRegenerate),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('local-reset-credentials-submit'),
          onPressed: _submit,
          child: Text(l10n.localResetCredentialsSubmit),
        ),
      ],
    );
  }
}
