import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/local_deployment_progress.dart';
import '../../widgets/local_deployment_progress_view.dart';

class LocalDeploymentProgressDialog extends StatefulWidget {
  const LocalDeploymentProgressDialog({
    super.key,
    required this.profileName,
    required this.progress,
    this.onCancel,
  });

  final String profileName;
  final ValueListenable<LocalDeploymentProgress?> progress;
  final VoidCallback? onCancel;

  @override
  State<LocalDeploymentProgressDialog> createState() =>
      _LocalDeploymentProgressDialogState();
}

class _LocalDeploymentProgressDialogState
    extends State<LocalDeploymentProgressDialog> {
  bool _cancelling = false;

  void _cancel() {
    if (_cancelling) return;
    setState(() => _cancelling = true);
    widget.onCancel?.call();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final canCancel = widget.onCancel != null && !_cancelling;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(l10n.localDeployingTitle(widget.profileName)),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_cancelling) const LocalDeploymentCancellingIndicator(),
                ValueListenableBuilder<LocalDeploymentProgress?>(
                  valueListenable: widget.progress,
                  builder: (context, value, _) =>
                      LocalDeploymentProgressView(progress: value),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const Key('local-deployment-cancel'),
            onPressed: canCancel ? _cancel : null,
            child: _cancelling
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 6),
                      Text(l10n.localDeployCancelling),
                    ],
                  )
                : Text(l10n.cancel),
          ),
        ],
      ),
    );
  }
}
