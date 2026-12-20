import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';

void main() {
  test('跟踪部署步骤并计算当前步骤与总体进度', () {
    final snapshots = <LocalDeploymentProgress>[];
    final tracker = LocalDeploymentProgressTracker(
      steps: const [
        LocalDeploymentStep.downloadSource,
        LocalDeploymentStep.prepareUv,
        LocalDeploymentStep.downloadPython,
        LocalDeploymentStep.createVenv,
        LocalDeploymentStep.installDependencies,
        LocalDeploymentStep.startInstance,
      ],
      onProgress: snapshots.add,
    );

    tracker.start(
      LocalDeploymentStep.downloadSource,
      progress: 0,
      detail: '1.0.8-beta.10',
    );
    expect(snapshots.last.currentStep, LocalDeploymentStep.downloadSource);
    expect(snapshots.last.currentProgress, 0);
    expect(snapshots.last.overallProgress, 0);

    tracker.update(LocalDeploymentStep.downloadSource, progress: 0.5);
    expect(snapshots.last.currentProgress, 0.5);
    expect(snapshots.last.overallProgress, closeTo(0.125, 0.0001));

    tracker.complete(LocalDeploymentStep.downloadSource);
    expect(snapshots.last.completedCount, 1);
    expect(snapshots.last.overallProgress, closeTo(0.25, 0.0001));
    expect(snapshots.last.currentStep, isNull);

    tracker.start(LocalDeploymentStep.installDependencies);
    expect(snapshots.last.currentStep, LocalDeploymentStep.installDependencies);
    expect(snapshots.last.currentProgress, isNull);
    expect(snapshots.last.overallProgress, closeTo(0.25, 0.0001));

    tracker.failActive(detail: 'network');
    expect(
      snapshots.last.currentState?.status,
      LocalDeploymentStepStatus.failed,
    );
    expect(snapshots.last.detail, 'network');
  });

  test('未知步骤会被忽略', () {
    final snapshots = <LocalDeploymentProgress>[];
    final tracker = LocalDeploymentProgressTracker(
      steps: const [LocalDeploymentStep.downloadSource],
      onProgress: snapshots.add,
    );
    tracker.start(LocalDeploymentStep.downloadSource);
    final count = snapshots.length;
    tracker.start(LocalDeploymentStep.downloadPython);
    tracker.complete(LocalDeploymentStep.createVenv);
    expect(snapshots.length, count);
    expect(snapshots.last.currentStep, LocalDeploymentStep.downloadSource);
  });

  test('字节进度格式化', () {
    expect(formatProgressBytes(512, 1024), '512 B / 1 KB');
    expect(formatProgressBytes(1024, 2048), '1 KB / 2 KB');
    expect(formatProgressBytes(2 * 1024 * 1024, null), '2.0 MB');
  });

  test('下载速度格式化', () {
    expect(formatProgressSpeed(0), '0 B/s');
    expect(formatProgressSpeed(512), '512 B/s');
    expect(formatProgressSpeed(2048), '2 KB/s');
    expect(formatProgressSpeed(1024 * 1024 * 2.5), '2.5 MB/s');
    expect(
      formatProgressTransfer(512, 1024, bytesPerSecond: 2048),
      '512 B / 1 KB · 2 KB/s',
    );
    expect(formatProgressTransfer(512, 1024), '512 B / 1 KB');
  });
}
