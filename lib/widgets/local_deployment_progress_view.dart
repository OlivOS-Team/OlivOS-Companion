import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../models/local_deployment_progress.dart';

/// Prominent spinner shown while a deployment cancellation is being applied.
class LocalDeploymentCancellingIndicator extends StatelessWidget {
  const LocalDeploymentCancellingIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      key: const Key('local-deployment-cancelling'),
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 38,
            height: 38,
            child: CircularProgressIndicator(
              strokeWidth: 4,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            l10n.localDeployCancelling,
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Displays detailed deployment steps with current-step and overall progress.
class LocalDeploymentProgressView extends StatelessWidget {
  const LocalDeploymentProgressView({super.key, required this.progress});

  final LocalDeploymentProgress? progress;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final value = progress;
    if (value == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Text(
              l10n.localPreparingInstance,
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
      );
    }
    final current = value.currentState;
    final overall = value.overallProgress;
    final overallText = overall == null
        ? l10n.localDeployProgressCount(
            value.completedCount,
            value.steps.length,
          )
        : '${(overall * 100).round()}% · '
              '${l10n.localDeployProgressCount(value.completedCount, value.steps.length)}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              l10n.localDeployProgressOverall,
              style: theme.textTheme.labelLarge,
            ),
            const Spacer(),
            Text(overallText, style: theme.textTheme.bodySmall),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: overall,
            minHeight: 6,
            backgroundColor: theme.colorScheme.outlineVariant.withValues(
              alpha: 0.5,
            ),
          ),
        ),
        if (current != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.6,
              ),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${l10n.localDeployProgressCurrent}: '
                        '${_stepLabel(l10n, current.step)}',
                        style: theme.textTheme.labelMedium,
                      ),
                    ),
                    if (current.progress != null)
                      Text(
                        '${(current.progress! * 100).round()}%',
                        style: theme.textTheme.labelSmall,
                      ),
                  ],
                ),
                if (current.detail != null &&
                    current.detail!.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    current.detail!,
                    style: theme.textTheme.bodySmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: current.progress,
                    minHeight: 4,
                    backgroundColor: theme.colorScheme.outlineVariant
                        .withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        for (final state in value.steps)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: _statusIcon(theme, state.status),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _stepLabel(l10n, state.step),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight:
                              state.status == LocalDeploymentStepStatus.active
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color:
                              state.status == LocalDeploymentStepStatus.pending
                              ? theme.colorScheme.onSurfaceVariant
                              : theme.colorScheme.onSurface,
                        ),
                      ),
                      if (state.step != value.currentStep &&
                          state.detail != null &&
                          state.detail!.trim().isNotEmpty)
                        Text(
                          state.detail!,
                          style: theme.textTheme.bodySmall,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _statusText(l10n, state),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: state.status == LocalDeploymentStepStatus.failed
                        ? theme.colorScheme.error
                        : state.status == LocalDeploymentStepStatus.active
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _statusIcon(ThemeData theme, LocalDeploymentStepStatus status) {
    switch (status) {
      case LocalDeploymentStepStatus.done:
        return Icon(
          Icons.check_circle,
          size: 18,
          color: theme.colorScheme.primary,
        );
      case LocalDeploymentStepStatus.failed:
        return Icon(Icons.error, size: 18, color: theme.colorScheme.error);
      case LocalDeploymentStepStatus.active:
        return const Padding(
          padding: EdgeInsets.all(1),
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case LocalDeploymentStepStatus.pending:
        return Icon(
          Icons.radio_button_unchecked,
          size: 16,
          color: theme.colorScheme.onSurfaceVariant,
        );
    }
  }

  String _statusText(AppLocalizations l10n, LocalDeploymentStepState state) {
    switch (state.status) {
      case LocalDeploymentStepStatus.done:
        return l10n.localDeployStepDone;
      case LocalDeploymentStepStatus.failed:
        return l10n.localDeployStepFailed;
      case LocalDeploymentStepStatus.active:
        if (state.progress != null) {
          return '${(state.progress! * 100).round()}%';
        }
        return l10n.localDeployStepActive;
      case LocalDeploymentStepStatus.pending:
        return l10n.localDeployStepPending;
    }
  }

  String _stepLabel(AppLocalizations l10n, LocalDeploymentStep step) {
    return switch (step) {
      LocalDeploymentStep.downloadSource => l10n.localDeployStepDownloadSource,
      LocalDeploymentStep.downloadRelease =>
        l10n.localDeployStepDownloadRelease,
      LocalDeploymentStep.exportData => l10n.localDeployStepExportData,
      LocalDeploymentStep.importData => l10n.localDeployStepImportData,
      LocalDeploymentStep.prepareUv => l10n.localDeployStepPrepareUv,
      LocalDeploymentStep.downloadPython => l10n.localDeployStepDownloadPython,
      LocalDeploymentStep.createVenv => l10n.localDeployStepCreateVenv,
      LocalDeploymentStep.installDependencies =>
        l10n.localDeployStepInstallDependencies,
      LocalDeploymentStep.startInstance => l10n.localDeployStepStartInstance,
    };
  }
}
