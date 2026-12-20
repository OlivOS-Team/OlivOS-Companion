import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/local_deployment_progress.dart';
import '../../widgets/local_deployment_progress_view.dart';

class LocalDeploymentProgressDialog extends StatelessWidget {
  const LocalDeploymentProgressDialog({
    super.key,
    required this.profileName,
    required this.progress,
  });

  final String profileName;
  final ValueListenable<LocalDeploymentProgress?> progress;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(l10n.localDeployingTitle(profileName)),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: ValueListenableBuilder<LocalDeploymentProgress?>(
              valueListenable: progress,
              builder: (context, value, _) =>
                  LocalDeploymentProgressView(progress: value),
            ),
          ),
        ),
      ),
    );
  }
}
