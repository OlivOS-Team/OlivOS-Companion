import 'package:material_ui/material_ui.dart';

import '../../data/local_instance_service.dart';
import '../../l10n/app_localizations.dart';

/// Prompts for a new local WebUI port for a local instance.
class LocalChangePortDialog extends StatefulWidget {
  const LocalChangePortDialog({
    super.key,
    required this.initialPort,
    this.reservedPorts = const <int>{},
    this.portAvailabilityChecker,
  });

  final int initialPort;

  /// Ports configured by other local instances; rejected without probing.
  final Set<int> reservedPorts;

  /// Overrides the loopback availability probe, mainly for tests.
  final Future<bool> Function(int port)? portAvailabilityChecker;

  @override
  State<LocalChangePortDialog> createState() => _LocalChangePortDialogState();
}

class _LocalChangePortDialogState extends State<LocalChangePortDialog> {
  late final TextEditingController _controller;
  String? _error;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.initialPort}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_checking) return;
    final l10n = AppLocalizations.of(context);
    final raw = _controller.text.trim();
    final port = int.tryParse(raw);
    if (port == null || port < 1 || port > 65535) {
      setState(() => _error = l10n.localPortInvalid);
      return;
    }
    if (port == widget.initialPort) {
      Navigator.of(context).pop();
      return;
    }
    if (widget.reservedPorts.contains(port)) {
      setState(() => _error = l10n.localPortInUse(port));
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
    });
    final checker = widget.portAvailabilityChecker ?? isLoopbackPortAvailable;
    var available = false;
    try {
      available = await checker(port);
    } catch (_) {
      available = false;
    }
    if (!mounted) return;
    if (!available) {
      setState(() {
        _checking = false;
        _error = l10n.localPortOccupied(port);
      });
      return;
    }
    Navigator.of(context).pop(port);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.localChangePortTitle),
      content: SizedBox(
        width: 420,
        child: TextField(
          key: const Key('local-change-port-field'),
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          decoration: InputDecoration(
            labelText: l10n.localChangePortFieldLabel,
            helperText: l10n.localChangePortHint,
            errorText: _error,
          ),
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _checking ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('local-change-port-confirm'),
          onPressed: _checking ? null : _submit,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
