import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/local_data_archive.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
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
  Future<InstanceProfile> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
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
    return profile;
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

class _CancelableLocalService extends _FakeLocalService {
  final active = <String, LocalOperationCancellation>{};
  final started = Completer<void>();

  @override
  Future<InstanceProfile> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    active[profile.id] = cancellation!;
    if (!started.isCompleted) started.complete();
    await cancellation.whenCancelled;
    cancellation.throwIfCancelled();
    return profile;
  }

  @override
  Future<void> stopInstance(String instanceId) async {
    active.remove(instanceId)?.cancel();
    _setState(instanceId, LocalInstanceState.stopped);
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
    expect(await clientA.claimAutoStart(), isTrue);
    expect(await clientB.claimAutoStart(), isFalse);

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
    final started = await clientA.startInstance(
      profile: profile,
      password: 'secret-password',
      onProgress: progress.add,
    );
    expect(started.id, 'local-1');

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
    expect(updated.unchanged, isFalse);

    fake.updateUnchanged = true;
    final noop = await client.updateInstanceSource(
      profile: updated.profile,
      tag: '1.0.9',
      runtimeMode: LocalRuntimeMode.release,
    );
    expect(noop.unchanged, isTrue);
  });

  test('运行时服务支持数据包检查、导出与导入 RPC', () async {
    final temp = await Directory.systemTemp.createTemp(
      'olivos-runtime-service-',
    );
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final fake = _FakeTransferLocalService();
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

    final info = await client.inspectInstanceDataArchive('/tmp/info.zip');
    expect(fake.lastArchivePath, '/tmp/info.zip');
    expect(info.archivePath, '/tmp/info.zip');
    expect(info.manifest.tag, '1.0.8-beta.10');
    expect(info.manifest.runtimeMode, LocalRuntimeMode.release);
    expect(info.fileCount, 2);
    expect(info.totalBytes, 30);
    expect(info.files, ['conf/config.json', 'plugin/conf/db']);

    const profile = InstanceProfile(
      id: 'local-1',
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
    final exportProgress = <LocalDeploymentProgress>[];
    final saved = await client.exportInstanceData(
      profile: profile,
      destinationPath: '/tmp/out.zip',
      appVersion: '0.9.0',
      onProgress: exportProgress.add,
    );
    expect(fake.lastExportProfile?.id, 'local-1');
    expect(fake.lastDestination, '/tmp/out.zip');
    expect(fake.lastAppVersion, '0.9.0');
    expect(saved, '/tmp/out.zip');
    expect(exportProgress.last.isComplete, isTrue);

    final importProgress = <LocalDeploymentProgress>[];
    final creation = await client.importInstanceData(
      archivePath: '/tmp/info.zip',
      instanceId: 'release-1',
      name: '导入',
      tag: '1.0.8-beta.10',
      runtimeMode: LocalRuntimeMode.release,
      port: 20500,
      instanceDir: r'D:\inst2',
      onProgress: importProgress.add,
    );
    expect(fake.lastImportArchive, '/tmp/info.zip');
    expect(fake.lastImportInstanceId, 'release-1');
    expect(fake.lastImportName, '导入');
    expect(fake.lastImportTag, '1.0.8-beta.10');
    expect(fake.lastImportRuntimeMode, LocalRuntimeMode.release);
    expect(fake.lastImportPort, 20500);
    expect(fake.lastImportInstanceDir, r'D:\inst2');
    expect(creation.profile.id, 'release-1');
    expect(creation.profile.local?.isRelease, isTrue);
    expect(creation.snapshot, isNull);
    expect(creation.releaseExecutable?.tag, '1.0.8-beta.10');
    expect(importProgress.last.isComplete, isTrue);
  });

  test('数据包信息可完整往返编码', () {
    final info = LocalInstanceArchiveInfo(
      archivePath: '/tmp/data.zip',
      manifest: LocalInstanceArchiveManifest(
        format: localInstanceArchiveFormat,
        version: localInstanceArchiveVersion,
        createdAt: DateTime.utc(2026, 12, 21),
        instanceName: '测试',
        tag: '1.0.8-beta.10',
        runtimeMode: LocalRuntimeMode.release,
        includedRoots: const ['conf', 'plugin', 'data'],
        excludedPaths: const ['conf/webui_auth.json'],
        appVersion: '0.9.0',
      ),
      fileCount: 3,
      totalBytes: 42,
      skippedCount: 1,
      files: const ['conf/config.json'],
    );

    final decoded = decodeInstanceArchiveInfo(encodeInstanceArchiveInfo(info));
    expect(decoded.archivePath, info.archivePath);
    expect(decoded.manifest.format, localInstanceArchiveFormat);
    expect(decoded.manifest.version, 1);
    expect(decoded.manifest.createdAt, DateTime.utc(2026, 12, 21));
    expect(decoded.manifest.instanceName, '测试');
    expect(decoded.manifest.tag, '1.0.8-beta.10');
    expect(decoded.manifest.runtimeMode, LocalRuntimeMode.release);
    expect(decoded.manifest.appVersion, '0.9.0');
    expect(decoded.fileCount, 3);
    expect(decoded.totalBytes, 42);
    expect(decoded.skippedCount, 1);
    expect(decoded.files, ['conf/config.json']);
    expect(() => decodeInstanceArchiveInfo('bad'), throwsFormatException);
  });

  test('运行时服务统计已连接窗口并广播退出请求', () async {
    final temp = await Directory.systemTemp.createTemp(
      'olivos-runtime-service-',
    );
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final host = LocalRuntimeServiceHost(
      service: _FakeLocalService(),
      dataDirectory: temp,
      acquireLock: () async => true,
      enableIdleExit: false,
    );
    await host.start();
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

    expect(await clientA.windowCount(), 2);
    expect(await clientB.windowCount(), 2);

    var quitA = 0;
    var quitB = 0;
    clientA.onQuitRequested = () async => quitA++;
    clientB.onQuitRequested = () async => quitB++;
    await clientA.quitAllWindows();
    await _waitFor(() => quitA == 1 && quitB == 1);
    expect(quitA, 1);
    expect(quitB, 1);
  });

  test('共享服务支持按请求取消与未被阻塞的 stopInstance', () async {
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

    Future<(LocalRuntimeServiceHost, LocalInstanceServiceClient)> setUpServer(
      _CancelableLocalService fake,
      Directory temp,
    ) async {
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
      await client.ensureConnected();
      return (host, client);
    }

    // cancelOperation 取消执行中的请求。
    final tempA = await Directory.systemTemp.createTemp('olivos-rpc-cancel-');
    final fakeA = _CancelableLocalService();
    final (hostA, clientA) = await setUpServer(fakeA, tempA);
    addTearDown(() async {
      await clientA.dispose();
      await hostA.close();
      await tempA.delete(recursive: true);
    });
    final token = LocalOperationCancellation();
    final startFuture = clientA.startInstance(
      profile: profile,
      password: 'secret',
      cancellation: token,
    );
    final expectation = expectLater(
      startFuture,
      throwsA(isA<LocalInstanceCancelledException>()),
    );
    await fakeA.started.future;
    token.cancel();
    await expectation;

    // stopInstance 不排在长启动请求之后，并能取消正在进行的启动。
    final tempB = await Directory.systemTemp.createTemp('olivos-rpc-stop-');
    final fakeB = _CancelableLocalService();
    final hostB = LocalRuntimeServiceHost(
      service: fakeB,
      dataDirectory: tempB,
      acquireLock: () async => true,
      enableIdleExit: false,
    );
    await hostB.start();
    final clientB1 = LocalInstanceServiceClient(
      dataDirectory: tempB,
      autoConnect: false,
    );
    final clientB2 = LocalInstanceServiceClient(
      dataDirectory: tempB,
      autoConnect: false,
    );
    addTearDown(() async {
      await clientB1.dispose();
      await clientB2.dispose();
      await hostB.close();
      await tempB.delete(recursive: true);
    });
    await clientB1.ensureConnected();
    await clientB2.ensureConnected();
    final blockingStart = clientB1.startInstance(
      profile: profile,
      password: 'secret',
    );
    final cancelExpectation = expectLater(
      blockingStart,
      throwsA(isA<LocalInstanceCancelledException>()),
    );
    await fakeB.started.future;
    await clientB2.stopInstance('local-1').timeout(const Duration(seconds: 2));
    await cancelExpectation;
  });
}

class _FakeReleaseLocalService extends _FakeLocalService {
  LocalRuntimeMode? lastRuntimeMode;
  LocalRuntimeMode? lastUpdateRuntimeMode;
  bool updateUnchanged = false;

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
    LocalOperationCancellation? cancellation,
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
    LocalOperationCancellation? cancellation,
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
      unchanged: updateUnchanged,
    );
  }
}

class _FakeTransferLocalService extends _FakeLocalService {
  String? lastArchivePath;
  String? lastDestination;
  String? lastAppVersion;
  InstanceProfile? lastExportProfile;
  String? lastImportArchive;
  String? lastImportInstanceId;
  String? lastImportName;
  String? lastImportTag;
  LocalRuntimeMode? lastImportRuntimeMode;
  int? lastImportPort;
  String? lastImportInstanceDir;

  @override
  Future<LocalInstanceArchiveInfo> inspectInstanceDataArchive(
    String archivePath, {
    LocalInstanceArchiveLimits limits = const LocalInstanceArchiveLimits(),
  }) async {
    lastArchivePath = archivePath;
    return LocalInstanceArchiveInfo(
      archivePath: archivePath,
      manifest: LocalInstanceArchiveManifest(
        format: localInstanceArchiveFormat,
        version: localInstanceArchiveVersion,
        createdAt: DateTime.utc(2026, 12, 21),
        instanceName: '测试实例',
        tag: '1.0.8-beta.10',
        runtimeMode: LocalRuntimeMode.release,
        includedRoots: const ['conf', 'plugin', 'data'],
        excludedPaths: const [],
        appVersion: '0.9.0',
      ),
      fileCount: 2,
      totalBytes: 30,
      skippedCount: 0,
      files: const ['conf/config.json', 'plugin/conf/db'],
    );
  }

  @override
  Future<String> exportInstanceData({
    required InstanceProfile profile,
    required String destinationPath,
    String? appVersion,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    lastExportProfile = profile;
    lastDestination = destinationPath;
    lastAppVersion = appVersion;
    final tracker = LocalDeploymentProgressTracker(
      steps: const [LocalDeploymentStep.exportData],
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(LocalDeploymentStep.exportData, progress: 0.2);
    tracker.update(
      LocalDeploymentStep.exportData,
      progress: 0.6,
      detail: 'conf/config.json',
    );
    tracker.complete(LocalDeploymentStep.exportData, detail: destinationPath);
    return destinationPath;
  }

  @override
  Future<LocalInstanceCreation> importInstanceData({
    required String archivePath,
    String? instanceId,
    String? name,
    String? tag,
    String? pythonSelection,
    LocalRuntimeMode? runtimeMode,
    int? port,
    String? instanceDir,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    lastImportArchive = archivePath;
    lastImportInstanceId = instanceId;
    lastImportName = name;
    lastImportTag = tag;
    lastImportRuntimeMode = runtimeMode;
    lastImportPort = port;
    lastImportInstanceDir = instanceDir;
    final tracker = LocalDeploymentProgressTracker(
      steps: const [
        LocalDeploymentStep.importData,
        LocalDeploymentStep.downloadRelease,
      ],
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(LocalDeploymentStep.importData, progress: 0.2);
    tracker.complete(LocalDeploymentStep.importData);
    tracker.start(LocalDeploymentStep.downloadRelease, progress: 0.5);
    tracker.complete(LocalDeploymentStep.downloadRelease);
    const profile = InstanceProfile(
      id: 'release-1',
      name: '导入',
      baseUrl: 'http://127.0.0.1:20500',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '',
        instanceDir: r'D:\inst2',
        port: 20500,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: r'D:\inst2\runtime\OlivOS.exe',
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
        executablePath: r'D:\inst2\runtime\OlivOS.exe',
      ),
    );
  }
}
