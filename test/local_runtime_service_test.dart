import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_runtime_service_client.dart';
import 'package:olivos_companion/data/local_runtime_service_host.dart';
import 'package:olivos_companion/data/local_runtime_service_protocol.dart';
import 'package:olivos_companion/data/release_assets.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';

Future<void> _waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for runtime service state');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class _FakeLocalService extends LocalInstanceService {
  final _controller =
      StreamController<Map<String, LocalInstanceState>>.broadcast();
  final Map<String, LocalInstanceState> _states = {};

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream => _controller.stream;

  @override
  LocalInstanceState stateOf(String instanceId) =>
      _states[instanceId] ?? LocalInstanceState.stopped;

  void _setState(String id, LocalInstanceState state) {
    _states[id] = state;
    if (!_controller.isClosed) {
      _controller.add(Map<String, LocalInstanceState>.unmodifiable(_states));
    }
  }

  @override
  Future<void> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
  }) async {
    final tracker = LocalDeploymentProgressTracker(
      steps: const [LocalDeploymentStep.startInstance],
      onProgress: onProgress ?? (_) {},
    );
    _setState(
      profile.id,
      const LocalInstanceState(status: LocalInstanceStateStatus.preparing),
    );
    tracker.start(LocalDeploymentStep.startInstance, progress: 0.2);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    tracker.update(
      LocalDeploymentStep.startInstance,
      progress: 0.8,
      detail: profile.id,
    );
    _setState(
      profile.id,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.running,
        pid: 1234,
      ),
    );
    tracker.complete(LocalDeploymentStep.startInstance);
  }

  @override
  Future<void> stopInstance(String instanceId) async {
    _setState(instanceId, LocalInstanceState.stopped);
  }

  @override
  Future<void> stopAll() async {
    for (final id in _states.keys.toList()) {
      _setState(id, LocalInstanceState.stopped);
    }
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

void main() {
  test('运行时服务在多个客户端之间共享状态和进度', () async {
    final temp = await Directory.systemTemp.createTemp(
      'olivos-runtime-service-',
    );
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final fake = _FakeLocalService();
    final host = LocalRuntimeServiceHost(
      service: fake,
      dataDirectory: temp,
      acquireLock: () async => true,
      enableIdleExit: false,
    );
    await host.start();
    final discoveryFile = File(
      '${temp.path}${Platform.pathSeparator}$runtimeServiceDiscoveryFileName',
    );
    expect(await discoveryFile.exists(), isTrue);
    final discovery = RuntimeServiceDiscovery.tryParse(
      jsonDecode(await discoveryFile.readAsString()),
    );
    expect(discovery, isNotNull);

    final clientA = LocalInstanceServiceClient(
      dataDirectory: temp,
      autoConnect: false,
    );
    final clientB = LocalInstanceServiceClient(
      dataDirectory: temp,
      autoConnect: false,
    );
    addTearDown(() async {
      await clientA.dispose();
      await clientB.dispose();
      await host.close();
    });
    await clientA.ensureConnected();
    await clientB.ensureConnected();
    expect(clientA.stateOf('missing'), LocalInstanceState.stopped);

    const profile = InstanceProfile(
      id: 'local-1',
      name: 'test',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '/src',
        instanceDir: '/inst',
        port: 20480,
      ),
    );
    final progress = <LocalDeploymentProgress>[];
    await clientA.startInstance(
      profile: profile,
      password: 'secret-password',
      onProgress: progress.add,
    );

    expect(progress, isNotEmpty);
    expect(progress.last.isComplete, isTrue);
    await _waitFor(
      () =>
          clientA.stateOf('local-1').isRunning &&
          clientB.stateOf('local-1').isRunning,
    );
    expect(clientA.stateOf('local-1').isRunning, isTrue);

    final lateClient = LocalInstanceServiceClient(
      dataDirectory: temp,
      autoConnect: false,
    );
    addTearDown(lateClient.dispose);
    await lateClient.ensureConnected();
    expect(lateClient.stateOf('local-1').isRunning, isTrue);

    await clientB.stopInstance('local-1');
    await _waitFor(
      () =>
          clientA.stateOf('local-1').status ==
              LocalInstanceStateStatus.stopped &&
          clientB.stateOf('local-1').status == LocalInstanceStateStatus.stopped,
    );
  });

  test('运行时服务锁已被占用时拒绝启动', () async {
    final temp = await Directory.systemTemp.createTemp(
      'olivos-runtime-service-',
    );
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final host = LocalRuntimeServiceHost(
      service: _FakeLocalService(),
      dataDirectory: temp,
      acquireLock: () async => false,
      enableIdleExit: false,
    );
    await expectLater(
      host.start(),
      throwsA(isA<LocalRuntimeServiceAlreadyRunningException>()),
    );
  });

  test('部署进度可完整往返编码', () {
    final progress = LocalDeploymentProgress(
      steps: const [
        LocalDeploymentStepState(
          step: LocalDeploymentStep.downloadSource,
          status: LocalDeploymentStepStatus.done,
          progress: 1,
          detail: '1.0.8',
        ),
        LocalDeploymentStepState(
          step: LocalDeploymentStep.downloadRelease,
          status: LocalDeploymentStepStatus.done,
          progress: 1,
          detail: 'OlivOS-Win-CLI.zip',
        ),
        LocalDeploymentStepState(
          step: LocalDeploymentStep.downloadPython,
          status: LocalDeploymentStepStatus.active,
          progress: 0.4,
          detail: 'Python 3.11',
        ),
      ],
      currentStep: LocalDeploymentStep.downloadPython,
      currentProgress: 0.4,
      overallProgress: 0.5,
      detail: 'Python 3.11',
    );
    final decoded = decodeProgress(encodeProgress(progress));
    expect(decoded.steps, hasLength(3));
    expect(decoded.steps.first.status, LocalDeploymentStepStatus.done);
    expect(decoded.steps[1].step, LocalDeploymentStep.downloadRelease);
    expect(decoded.currentStep, LocalDeploymentStep.downloadPython);
    expect(decoded.currentProgress, 0.4);
    expect(decoded.overallProgress, 0.5);

    final unknown = decodeProgress(<String, Object?>{
      'steps': [
        {'step': 'futureStep', 'status': 'done'},
        {'step': 'downloadRelease', 'status': 'futureStatus'},
        {'step': 'downloadRelease', 'status': 'active', 'progress': 0.3},
      ],
      'currentStep': 'futureStep',
    });
    expect(unknown.steps, hasLength(1));
    expect(unknown.steps.single.step, LocalDeploymentStep.downloadRelease);
    expect(unknown.currentStep, isNull);
  });

  test('发布成品可执行信息可完整往返编码', () {
    const info = ReleaseExecutableInfo(
      tag: '1.0.8-beta.10',
      assetName: 'OlivOS-Win-CLI.zip',
      sha256Digest:
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      size: 123456,
      routeId: 'gh-proxy-com',
      executablePath: r'D:\inst\runtime\OlivOS.exe',
    );

    final decoded = decodeReleaseExecutableInfo(
      encodeReleaseExecutableInfo(info),
    );

    expect(decoded, isNotNull);
    expect(decoded!.tag, info.tag);
    expect(decoded.assetName, info.assetName);
    expect(decoded.sha256Digest, info.sha256Digest);
    expect(decoded.size, info.size);
    expect(decoded.routeId, info.routeId);
    expect(decoded.executablePath, info.executablePath);
    expect(decodeReleaseExecutableInfo(null), isNull);
    expect(decodeReleaseExecutableInfo({'tag': 'x'}), isNull);
  });

  test('运行时服务透传发布成品创建参数与结果', () async {
    final temp = await Directory.systemTemp.createTemp(
      'olivos-runtime-service-',
    );
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final fake = _FakeReleaseLocalService();
    final host = LocalRuntimeServiceHost(
      service: fake,
      dataDirectory: temp,
      acquireLock: () async => true,
      enableIdleExit: false,
    );
    await host.start();
    final client = LocalInstanceServiceClient(
      dataDirectory: temp,
      autoConnect: false,
    );
    addTearDown(() async {
      await client.dispose();
      await host.close();
    });
    await client.ensureConnected();

    final creation = await client.createInstance(
      name: 'release',
      tag: '1.0.8-beta.10',
      pythonSelection: '',
      runtimeMode: LocalRuntimeMode.release,
      port: 20480,
    );

    expect(fake.lastRuntimeMode, LocalRuntimeMode.release);
    expect(creation.snapshot, isNull);
    expect(creation.profile.local?.isRelease, isTrue);
    expect(
      creation.profile.local?.executablePath,
      r'D:\inst\runtime\OlivOS.exe',
    );
    expect(creation.releaseExecutable?.assetName, 'OlivOS-Win-CLI.zip');

    final updated = await client.updateInstanceSource(
      profile: creation.profile,
      tag: '1.0.9',
      runtimeMode: LocalRuntimeMode.release,
    );
    expect(fake.lastUpdateRuntimeMode, LocalRuntimeMode.release);
    expect(updated.snapshot, isNull);
    expect(updated.profile.local?.tag, '1.0.9');
    expect(updated.releaseExecutable?.tag, '1.0.9');
  });
}

class _FakeReleaseLocalService extends _FakeLocalService {
  LocalRuntimeMode? lastRuntimeMode;
  LocalRuntimeMode? lastUpdateRuntimeMode;

  @override
  Future<LocalInstanceCreation> createInstance({
    String? instanceId,
    required String name,
    required String tag,
    required String pythonSelection,
    LocalRuntimeMode runtimeMode = LocalRuntimeMode.source,
    int? port,
    String? instanceDir,
    LocalDeploymentProgressCallback? onProgress,
  }) async {
    lastRuntimeMode = runtimeMode;
    const profile = InstanceProfile(
      id: 'release-1',
      name: 'release',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '',
        instanceDir: r'D:\inst',
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: r'D:\inst\runtime\OlivOS.exe',
      ),
    );
    return const LocalInstanceCreation(
      profile: profile,
      password: 'secret',
      releaseExecutable: ReleaseExecutableInfo(
        tag: '1.0.8-beta.10',
        assetName: 'OlivOS-Win-CLI.zip',
        sha256Digest:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        size: 100,
        routeId: 'direct',
        executablePath: r'D:\inst\runtime\OlivOS.exe',
      ),
    );
  }

  @override
  Future<LocalInstanceUpdateResult> updateInstanceSource({
    required InstanceProfile profile,
    required String tag,
    String? pythonSelection,
    LocalRuntimeMode? runtimeMode,
    LocalDeploymentProgressCallback? onProgress,
  }) async {
    lastUpdateRuntimeMode = runtimeMode;
    final newConfig = profile.local!.copyWith(
      tag: tag,
      runtimeMode: LocalRuntimeMode.release,
      sourceDir: '',
      executablePath: r'D:\inst\runtime\OlivOS.exe',
    );
    return LocalInstanceUpdateResult(
      profile: profile.copyWith(local: newConfig),
      releaseExecutable: ReleaseExecutableInfo(
        tag: tag,
        assetName: 'OlivOS-Win-CLI.zip',
        sha256Digest:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        size: 100,
        routeId: 'direct',
        executablePath: r'D:\inst\runtime\OlivOS.exe',
      ),
      wasRunning: false,
    );
  }
}
