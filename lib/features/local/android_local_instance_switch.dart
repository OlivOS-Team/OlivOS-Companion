import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform_capabilities.dart';
import '../../data/local_instance_runtime.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../state/instances_provider.dart';
import '../../state/local_instances_provider.dart';

enum AndroidLocalSwitchGate {
  proceed,
  targetTransitioning,
  busy,
  needsConfirmation,
}

class AndroidLocalSwitchEvaluation {
  const AndroidLocalSwitchEvaluation(this.gate, [this.activeInstanceId]);

  final AndroidLocalSwitchGate gate;
  final String? activeInstanceId;
}

/// Pure state classification for Android single-instance switching.
AndroidLocalSwitchEvaluation evaluateAndroidLocalInstanceSwitch({
  required String targetInstanceId,
  required Map<String, LocalInstanceState> states,
}) {
  final targetState = states[targetInstanceId] ?? LocalInstanceState.stopped;
  if (targetState.isTransitioning) {
    return const AndroidLocalSwitchEvaluation(
      AndroidLocalSwitchGate.targetTransitioning,
    );
  }
  for (final entry in states.entries) {
    if (entry.key == targetInstanceId) continue;
    if (entry.value.isTransitioning) {
      return const AndroidLocalSwitchEvaluation(AndroidLocalSwitchGate.busy);
    }
  }
  for (final entry in states.entries) {
    if (entry.key == targetInstanceId) continue;
    if (entry.value.isRunning) {
      return AndroidLocalSwitchEvaluation(
        AndroidLocalSwitchGate.needsConfirmation,
        entry.key,
      );
    }
  }
  return const AndroidLocalSwitchEvaluation(AndroidLocalSwitchGate.proceed);
}

class AndroidLocalInstanceSwitchDeps {
  const AndroidLocalInstanceSwitchDeps({
    required this.androidRuntime,
    required this.waitForRestore,
    required this.readStates,
    required this.readProfiles,
    required this.stopInstance,
    required this.confirmSwitch,
    required this.showMessage,
    required this.targetTransitioningMessage,
    required this.busyMessage,
    required this.stopFailedMessage,
  });

  final bool androidRuntime;
  final Future<void> Function() waitForRestore;
  final Map<String, LocalInstanceState> Function() readStates;
  final List<InstanceProfile> Function() readProfiles;
  final Future<void> Function(String instanceId) stopInstance;
  final Future<bool?> Function(String currentName, String targetName)
  confirmSwitch;
  final void Function(String message) showMessage;
  final String Function() targetTransitioningMessage;
  final String Function() busyMessage;
  final String Function(Object error) stopFailedMessage;
}

/// Returns true when the caller should proceed to start [target].
Future<bool> runAndroidLocalInstanceSwitch(
  AndroidLocalInstanceSwitchDeps deps,
  InstanceProfile target,
) async {
  if (!deps.androidRuntime) return true;
  await deps.waitForRestore();
  final evaluation = evaluateAndroidLocalInstanceSwitch(
    targetInstanceId: target.id,
    states: deps.readStates(),
  );
  switch (evaluation.gate) {
    case AndroidLocalSwitchGate.proceed:
      return true;
    case AndroidLocalSwitchGate.targetTransitioning:
      deps.showMessage(deps.targetTransitioningMessage());
      return false;
    case AndroidLocalSwitchGate.busy:
      deps.showMessage(deps.busyMessage());
      return false;
    case AndroidLocalSwitchGate.needsConfirmation:
      final activeId = evaluation.activeInstanceId!;
      var currentName = activeId;
      for (final profile in deps.readProfiles()) {
        if (profile.id == activeId && profile.name.trim().isNotEmpty) {
          currentName = profile.name;
          break;
        }
      }
      final accepted = await deps.confirmSwitch(currentName, target.name);
      if (accepted != true) return false;
      try {
        await deps.stopInstance(activeId);
      } catch (error) {
        deps.showMessage(deps.stopFailedMessage(error));
        return false;
      }
      return true;
  }
}

class AndroidLocalSwitchConfirmDialog extends StatelessWidget {
  const AndroidLocalSwitchConfirmDialog({
    super.key,
    required this.currentName,
    required this.targetName,
  });

  final String currentName;
  final String targetName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      key: const Key('android-local-switch-dialog'),
      title: Text(l10n.androidLocalSwitchTitle),
      content: Text(l10n.androidLocalSwitchMessage(currentName, targetName)),
      actions: [
        TextButton(
          key: const Key('android-local-switch-cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('android-local-switch-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.androidLocalSwitchConfirm),
        ),
      ],
    );
  }
}

/// Gate called at the start of every Android local instance start flow.
Future<bool> prepareAndroidLocalInstanceStart({
  required BuildContext context,
  required WidgetRef ref,
  required InstanceProfile target,
  bool? androidRuntime,
  Future<bool?> Function(
    BuildContext context,
    String currentName,
    String targetName,
  )?
  confirm,
}) {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final notifier = ref.read(localInstanceStatesProvider.notifier);
  final deps = AndroidLocalInstanceSwitchDeps(
    androidRuntime: androidRuntime ?? usesAndroidLocalRuntime,
    waitForRestore: notifier.ensureRestored,
    readStates: () => ref.read(localInstanceStatesProvider),
    readProfiles: () =>
        ref.read(instancesProvider).value ?? const <InstanceProfile>[],
    stopInstance: notifier.stop,
    confirmSwitch: (currentName, targetName) {
      if (confirm != null) return confirm(context, currentName, targetName);
      return showDialog<bool>(
        context: context,
        builder: (_) => AndroidLocalSwitchConfirmDialog(
          currentName: currentName,
          targetName: targetName,
        ),
      );
    },
    showMessage: (message) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    },
    targetTransitioningMessage: () => l10n.localStartingInstance,
    busyMessage: () => l10n.androidLocalSwitchBusy,
    stopFailedMessage: (error) => l10n.localStopFailed('$error'),
  );
  return runAndroidLocalInstanceSwitch(deps, target);
}
