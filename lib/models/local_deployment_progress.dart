enum LocalDeploymentStep {
  downloadSource,
  downloadRelease,
  exportData,
  importData,
  prepareUv,
  downloadPython,
  createVenv,
  installDependencies,
  startInstance,
}

enum LocalDeploymentStepStatus { pending, active, done, failed }

class LocalDeploymentStepState {
  const LocalDeploymentStepState({
    required this.step,
    this.status = LocalDeploymentStepStatus.pending,
    this.progress,
    this.detail,
  });

  final LocalDeploymentStep step;
  final LocalDeploymentStepStatus status;

  /// Current step progress in the range 0..1, or null when indeterminate.
  final double? progress;
  final String? detail;

  LocalDeploymentStepState copyWith({
    LocalDeploymentStepStatus? status,
    double? progress,
    String? detail,
  }) {
    return LocalDeploymentStepState(
      step: step,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      detail: detail ?? this.detail,
    );
  }
}

class LocalDeploymentProgress {
  const LocalDeploymentProgress({
    required this.steps,
    this.currentStep,
    this.currentProgress,
    this.overallProgress,
    this.detail,
  });

  final List<LocalDeploymentStepState> steps;
  final LocalDeploymentStep? currentStep;
  final double? currentProgress;
  final double? overallProgress;
  final String? detail;

  int get completedCount => steps
      .where((state) => state.status == LocalDeploymentStepStatus.done)
      .length;

  bool get isComplete =>
      steps.isNotEmpty &&
      steps.every((state) => state.status == LocalDeploymentStepStatus.done);

  LocalDeploymentStepState? get currentState {
    final step = currentStep;
    if (step == null) return null;
    for (final state in steps) {
      if (state.step == step) return state;
    }
    return null;
  }
}

typedef LocalDeploymentProgressCallback = void Function(
  LocalDeploymentProgress progress,
);

/// Formats transferred byte counts for progress details.
String formatProgressBytes(int received, int? total) {
  String format(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  if (total != null && total > 0) {
    return '${format(received)} / ${format(total)}';
  }
  return format(received);
}

/// Formats a transfer rate for progress details.
String formatProgressSpeed(double bytesPerSecond) {
  if (!bytesPerSecond.isFinite || bytesPerSecond <= 0) return '0 B/s';
  if (bytesPerSecond >= 1024 * 1024 * 1024) {
    return '${(bytesPerSecond / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB/s';
  }
  if (bytesPerSecond >= 1024 * 1024) {
    return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }
  if (bytesPerSecond >= 1024) {
    return '${(bytesPerSecond / 1024).toStringAsFixed(0)} KB/s';
  }
  return '${bytesPerSecond.round()} B/s';
}

/// Formats transferred bytes together with the current download speed.
String formatProgressTransfer(
  int received,
  int? total, {
  double? bytesPerSecond,
}) {
  final bytes = formatProgressBytes(received, total);
  if (bytesPerSecond == null ||
      !bytesPerSecond.isFinite ||
      bytesPerSecond <= 0) {
    return bytes;
  }
  return '$bytes · ${formatProgressSpeed(bytesPerSecond)}';
}

/// Sink used by lower-level services to report step state changes.
abstract class LocalDeploymentProgressSink {
  void start(LocalDeploymentStep step, {double? progress, String? detail});
  void update(LocalDeploymentStep step, {double? progress, String? detail});
  void complete(LocalDeploymentStep step, {String? detail});
  void fail(LocalDeploymentStep step, {String? detail});
  void failActive({String? detail});
}

class LocalDeploymentProgressTracker implements LocalDeploymentProgressSink {
  LocalDeploymentProgressTracker({
    required List<LocalDeploymentStep> steps,
    required this.onProgress,
  }) : _order = List.unmodifiable(steps),
       _states = <LocalDeploymentStep, LocalDeploymentStepState>{
         for (final step in steps) step: LocalDeploymentStepState(step: step),
       };

  final List<LocalDeploymentStep> _order;
  final Map<LocalDeploymentStep, LocalDeploymentStepState> _states;
  final LocalDeploymentProgressCallback onProgress;

  @override
  void start(LocalDeploymentStep step, {double? progress, String? detail}) {
    final previous = _states[step];
    if (previous == null) return;
    _states[step] = LocalDeploymentStepState(
      step: step,
      status: LocalDeploymentStepStatus.active,
      progress: progress ?? previous.progress,
      detail: detail ?? previous.detail,
    );
    _emit();
  }

  @override
  void update(LocalDeploymentStep step, {double? progress, String? detail}) {
    final previous = _states[step];
    if (previous == null) return;
    final status = previous.status == LocalDeploymentStepStatus.pending
        ? LocalDeploymentStepStatus.active
        : previous.status;
    _states[step] = LocalDeploymentStepState(
      step: step,
      status: status,
      progress: progress ?? previous.progress,
      detail: detail ?? previous.detail,
    );
    _emit();
  }

  @override
  void complete(LocalDeploymentStep step, {String? detail}) {
    final previous = _states[step];
    if (previous == null) return;
    _states[step] = LocalDeploymentStepState(
      step: step,
      status: LocalDeploymentStepStatus.done,
      progress: 1,
      detail: detail ?? previous.detail,
    );
    _emit();
  }

  @override
  void fail(LocalDeploymentStep step, {String? detail}) {
    final previous = _states[step];
    if (previous == null) return;
    _states[step] = LocalDeploymentStepState(
      step: step,
      status: LocalDeploymentStepStatus.failed,
      progress: previous.progress,
      detail: detail ?? previous.detail,
    );
    _emit();
  }

  @override
  void failActive({String? detail}) {
    for (final step in _order) {
      final state = _states[step];
      if (state != null && state.status == LocalDeploymentStepStatus.active) {
        fail(step, detail: detail);
        return;
      }
    }
  }

  void _emit() {
    final steps = <LocalDeploymentStepState>[
      for (final step in _order) _states[step]!,
    ];
    LocalDeploymentStepState? current;
    for (final state in steps) {
      if (state.status == LocalDeploymentStepStatus.active) {
        current = state;
        break;
      }
    }
    if (current == null) {
      for (final state in steps) {
        if (state.status == LocalDeploymentStepStatus.failed) {
          current = state;
          break;
        }
      }
    }
    double totalWeight = 0;
    double processedWeight = 0;
    for (final state in steps) {
      final weight = _stepWeight(state.step);
      totalWeight += weight;
      switch (state.status) {
        case LocalDeploymentStepStatus.done:
          processedWeight += weight;
        case LocalDeploymentStepStatus.active:
        case LocalDeploymentStepStatus.failed:
          processedWeight += weight * (state.progress ?? 0).clamp(0.0, 1.0);
        case LocalDeploymentStepStatus.pending:
          break;
      }
    }
    onProgress(
      LocalDeploymentProgress(
        steps: steps,
        currentStep: current?.step,
        currentProgress: current?.progress,
        overallProgress: totalWeight > 0
            ? (processedWeight / totalWeight).clamp(0.0, 1.0)
            : null,
        detail: current?.detail,
      ),
    );
  }

  double _stepWeight(LocalDeploymentStep step) {
    return switch (step) {
      LocalDeploymentStep.downloadSource => 25,
      LocalDeploymentStep.downloadRelease => 70,
      LocalDeploymentStep.exportData => 100,
      LocalDeploymentStep.importData => 20,
      LocalDeploymentStep.prepareUv => 5,
      LocalDeploymentStep.downloadPython => 30,
      LocalDeploymentStep.createVenv => 5,
      LocalDeploymentStep.installDependencies => 25,
      LocalDeploymentStep.startInstance => 10,
    };
  }
}
