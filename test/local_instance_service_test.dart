import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/core/platform_capabilities.dart';
import 'package:olivos_companion/data/instance_store.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/local_runtime.dart';
import 'package:olivos_companion/data/release_assets.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

const _tag = '1.0.8-beta.10';
const _rollingA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _rollingB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _rollingTree = 'main-tree';
const _rollingKnown = <String>{_rollingA, _rollingB};

MockClient _fakeRollingGitHub({
  required List<Uri> requests,
  required String Function() headSha,
}) {
  const files = <String, String>{'OlivOS/core.py': 'ok'};
  final archive = Archive();
  files.forEach((path, content) {
    archive.add(ArchiveFile.bytes('OlivOS-main/$path', utf8.encode(content)));
  });
  final zip = ZipEncoder().encodeBytes(archive);
  final tree = <String, dynamic>{
    'sha': _rollingTree,
    'truncated': false,
    'tree': [
      for (final entry in files.entries)
        <String, dynamic>{
          'path': entry.key,
          'type': 'blob',
          'sha': _blobSha(utf8.encode(entry.value)),
        },
    ],
  };
  return MockClient((request) async {
    requests.add(request.url);
    final url = request.url;
    if (url.host == 'api.github.com') {
      if (url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
        return http.Response(
          jsonEncode({
            'sha': headSha(),
            'commit': {
              'tree': {'sha': _rollingTree},
            },
          }),
          200,
        );
      }
      if (url.path.startsWith('/repos/OlivOS-Team/OlivOS/commits/')) {
        final sha = url.pathSegments.last;
        if (!_rollingKnown.contains(sha)) {
          return http.Response('not found', 404);
        }
        return http.Response(
          jsonEncode({
            'sha': sha,
            'commit': {
              'tree': {'sha': _rollingTree},
            },
          }),
          200,
        );
      }
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/trees/$_rollingTree') {
        return http.Response(jsonEncode(tree), 200);
      }
      return http.Response('not found', 404);
    }
    if (url.host == 'github.com' && url.path.endsWith('.zip')) {
      final name = url.pathSegments.last;
      final sha = name.substring(0, name.length - 4);
      if (_rollingKnown.contains(sha)) {
        return http.Response.bytes(zip, 200);
      }
    }
    return http.Response('not found', 404);
  });
}

LocalDirectories _testDirectories(Directory temp) {
  return LocalDirectories(
    root: temp,
    sources: Directory(p.join(temp.path, 'sources')),
    instances: Directory(p.join(temp.path, 'instances')),
    runtimes: Directory(p.join(temp.path, 'runtimes')),
    cache: Directory(p.join(temp.path, 'cache')),
  );
}

String _blobSha(List<int> bytes) {
  final header = utf8.encode('blob ${bytes.length}\u0000');
  return sha1.convert(<int>[...header, ...bytes]).toString();
}

MockClient _fakeGitHub({required List<Uri> requests, String tag = _tag}) {
  const files = <String, String>{'OlivOS/core.py': 'ok'};
  final archive = Archive();
  files.forEach((path, content) {
    archive.add(ArchiveFile.bytes('OlivOS-$tag/$path', utf8.encode(content)));
  });
  final zip = ZipEncoder().encodeBytes(archive);
  final tree = <String, dynamic>{
    'sha': 'tree-sha',
    'truncated': false,
    'tree': [
      for (final entry in files.entries)
        <String, dynamic>{
          'path': entry.key,
          'type': 'blob',
          'sha': _blobSha(utf8.encode(entry.value)),
        },
    ],
  };
  return MockClient((request) async {
    requests.add(request.url);
    final url = request.url;
    if (url.host == 'api.github.com') {
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/ref/tags/$tag') {
        return http.Response(
          jsonEncode({
            'object': {'type': 'commit', 'sha': 'commit-sha'},
          }),
          200,
        );
      }
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/commits/commit-sha') {
        return http.Response(
          jsonEncode({
            'tree': {'sha': 'tree-sha'},
          }),
          200,
        );
      }
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/trees/tree-sha') {
        return http.Response(jsonEncode(tree), 200);
      }
      return http.Response('not found', 404);
    }
    if (url.toString().endsWith('/archive/refs/tags/$tag.zip')) {
      return http.Response.bytes(zip, 200);
    }
    return http.Response('not found', 404);
  });
}

class _FakeRuntime implements LocalInstanceRuntimeContract {
  final _controller =
      StreamController<Map<String, LocalInstanceState>>.broadcast();

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream => _controller.stream;

  @override
  LocalInstanceState stateOf(String instanceId) => LocalInstanceState.stopped;

  @override
  Future<void> start({
    required InstanceProfile profile,
    required String pythonExecutable,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String password,
    String? language,
    LocalOperationCancellation? cancellation,
  }) async {}

  @override
  void markPreparing(String instanceId) {}

  @override
  void markWaiting(String instanceId) {}

  @override
  Future<void> resetWebUiPassword({
    required InstanceProfile profile,
    required String password,
  }) async {}

  @override
  Future<void> restoreRunningInstance() async {}

  @override
  Future<void> stop(String instanceId) async {}

  @override
  Future<void> stopAll() async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

class _RecordingRuntimeManager extends LocalRuntimeManager {
  _RecordingRuntimeManager()
    : super(
        isWindows: false,
        isMacOS: false,
        abi: Abi.linuxX64,
        uvExecutableOverride: '/fake/uv',
      );

  final calls = <({LocalInstanceConfig config, bool venvExisted})>[];

  @override
  Future<String> prepareEnvironment({
    required LocalInstancePaths paths,
    required LocalInstanceConfig config,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    bool forceDependencies = false,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    calls.add((
      config: config,
      venvExisted: await Directory(paths.venvDirectory).exists(),
    ));
    final pythonFile = File(paths.pythonExecutable(isWindows: false));
    await pythonFile.parent.create(recursive: true);
    await pythonFile.writeAsString('');
    return pythonFile.path;
  }
}

class _FakeReleaseAssets extends ReleaseAssetRepository {
  _FakeReleaseAssets({this.failMessage})
    : super(isWindows: false, isMacOS: false, abi: Abi.linuxX64);

  final String? failMessage;
  final calls = <String>[];
  void Function()? onInstall;

  @override
  Future<ReleaseExecutableInfo> ensureExecutable({
    required String tag,
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    bool force = false,
    Future<void> Function()? beforeInstall,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    calls.add(tag);
    progress?.start(
      LocalDeploymentStep.downloadRelease,
      progress: 0.5,
      detail: tag,
    );
    if (failMessage != null) {
      progress?.fail(LocalDeploymentStep.downloadRelease, detail: failMessage);
      throw ReleaseAssetException(failMessage!);
    }
    if (beforeInstall != null) await beforeInstall();
    onInstall?.call();
    final executablePath = paths.releaseExecutablePath(isWindows: false);
    await Directory(p.dirname(executablePath)).create(recursive: true);
    await File(executablePath).writeAsString('release-$tag');
    await File(paths.releaseMetadataPath).writeAsString(
      jsonEncode({
        'version': 1,
        'tag': tag,
        'assetName': 'OlivOS-Linux.zip',
        'sha256': 'a' * 64,
        'size': 10,
        'platform': 'linux-x64',
        'routeId': 'direct',
        'executableName': 'OlivOS',
        'installedAt': DateTime.now().toUtc().toIso8601String(),
      }),
    );
    progress?.complete(LocalDeploymentStep.downloadRelease, detail: tag);
    return ReleaseExecutableInfo(
      tag: tag,
      assetName: 'OlivOS-Linux.zip',
      sha256Digest: 'a' * 64,
      size: 10,
      routeId: 'direct',
      executablePath: executablePath,
    );
  }
}

class _RecordingRuntime extends _FakeRuntime {
  final starts =
      <
        ({
          InstanceProfile profile,
          String pythonExecutable,
          String? language,
          String password,
        })
      >[];
  final stops = <String>[];
  final Map<String, LocalInstanceState> states = {};
  void Function(String instanceId)? onStop;

  @override
  LocalInstanceState stateOf(String instanceId) =>
      states[instanceId] ?? LocalInstanceState.stopped;

  @override
  Future<void> start({
    required InstanceProfile profile,
    required String pythonExecutable,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String password,
    String? language,
    LocalOperationCancellation? cancellation,
  }) async {
    starts.add((
      profile: profile,
      pythonExecutable: pythonExecutable,
      language: language,
      password: password,
    ));
    states[profile.id] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );
  }

  @override
  Future<void> stop(String instanceId) async {
    stops.add(instanceId);
    onStop?.call(instanceId);
    states[instanceId] = LocalInstanceState.stopped;
  }
}

LocalInstancePaths _releasePaths(Directory temp, String id) {
  return LocalInstancePaths(
    LocalInstanceConfig(
      tag: _tag,
      sourceDir: '',
      instanceDir: p.join(temp.path, 'instances', id),
      port: 20480,
      runtimeMode: LocalRuntimeMode.release,
      executablePath: p.join(temp.path, 'instances', id, 'runtime', 'OlivOS'),
    ),
  );
}

void main() {
  test('findAvailableLocalPort 跳过被占用端口', () async {
    final port = await findAvailableLocalPort(
      startPort: 20480,
      isAvailable: (candidate) async => candidate == 20482,
    );
    expect(port, 20482);
  });

  test('findAvailableLocalPort 跳过其他实例保留的端口', () async {
    final port = await findAvailableLocalPort(
      startPort: 20480,
      excludePorts: const {20480, 20481},
      isAvailable: (candidate) async => true,
    );
    expect(port, 20482);
  });

  test('findAvailableLocalPort 无可用端口时抛出异常', () async {
    await expectLater(
      findAvailableLocalPort(
        startPort: 20480,
        attempts: 3,
        isAvailable: (_) async => false,
      ),
      throwsA(isA<LocalInstanceException>()),
    );
  });

  test('createInstance 下载源码并生成本地实例配置与随机密码', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final requests = <Uri>[];
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeGitHub(requests: requests),
      ),
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20490,
      idGenerator: () => 'local-test-id',
    );

    final creation = await service.createInstance(
      name: '  测试实例  ',
      tag: _tag,
      pythonSelection: 'managed:3.12',
    );

    final profile = creation.profile;
    expect(profile.id, 'local-test-id');
    expect(profile.name, '测试实例');
    expect(profile.baseUrl, 'http://127.0.0.1:20490');
    expect(profile.kind, InstanceKind.local);
    expect(profile.isLocal, isTrue);
    expect(profile.local?.tag, _tag);
    expect(profile.local?.port, 20490);
    expect(profile.local?.python, 'managed:3.12');
    expect(profile.local?.sourceDir, p.join(temp.path, 'sources', _tag));
    expect(
      profile.local?.instanceDir,
      p.join(temp.path, 'instances', 'local-test-id'),
    );
    expect(creation.password.length, greaterThanOrEqualTo(24));
    expect(creation.snapshot?.commitSha, 'commit-sha');
    expect(Directory(p.join(temp.path, 'sources', _tag)).existsSync(), isTrue);
    final patchFile = File(LocalInstancePaths(profile.local!).patchConfPath);
    expect(patchFile.existsSync(), isTrue);
    final patchConfig =
        jsonDecode(patchFile.readAsStringSync()) as Map<String, dynamic>;
    expect(
      (((patchConfig['models'] as Map)['OlivOS_webUI'] as Map)['server']
          as Map)['port'],
      20490,
    );
  });

  test('createInstance 支持覆盖实例目录与端口、空名称回退', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(client: _fakeGitHub(requests: [])),
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20490,
      idGenerator: () => 'local-test-id',
    );

    final creation = await service.createInstance(
      instanceId: 'preview-id',
      name: '   ',
      tag: _tag,
      pythonSelection: 'managed:3.11',
      port: 20555,
      instanceDir: p.join(temp.path, 'custom-instance'),
    );

    expect(creation.profile.id, 'preview-id');
    expect(creation.profile.name, 'OlivOS $_tag');
    expect(creation.profile.local?.port, 20555);
    expect(
      creation.profile.local?.instanceDir,
      p.join(temp.path, 'custom-instance'),
    );
    expect(creation.profile.baseUrl, 'http://127.0.0.1:20555');
  });

  test('createInstance 自动分配端口时避开已有本地实例端口', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    await InstanceStore(dataDirectory: temp).saveProfiles(const [
      InstanceProfile(
        id: 'existing-local',
        name: '已有实例',
        baseUrl: 'http://127.0.0.1:20480',
        kind: InstanceKind.local,
        local: LocalInstanceConfig(
          tag: _tag,
          sourceDir: '/src',
          instanceDir: '/inst/existing-local',
          port: 20480,
        ),
      ),
    ]);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(client: _fakeGitHub(requests: [])),
      directoriesResolver: (_) async => directories,
      idGenerator: () => 'fresh-local',
    );

    final creation = await service.createInstance(
      name: '新实例',
      tag: _tag,
      pythonSelection: 'managed:3.11',
    );

    final chosenPort = creation.profile.local!.port;
    expect(chosenPort, isNot(20480));
    expect(chosenPort, greaterThan(20480));
    expect(creation.profile.baseUrl, 'http://127.0.0.1:$chosenPort');
  });

  test('createInstance 拒绝与其他本地实例冲突的手动端口', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    await InstanceStore(dataDirectory: temp).saveProfiles(const [
      InstanceProfile(
        id: 'existing-local',
        name: '已有实例',
        baseUrl: 'http://127.0.0.1:20480',
        kind: InstanceKind.local,
        local: LocalInstanceConfig(
          tag: _tag,
          sourceDir: '/src',
          instanceDir: '/inst/existing-local',
          port: 20480,
        ),
      ),
    ]);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(client: _fakeGitHub(requests: [])),
      directoriesResolver: (_) async => directories,
      idGenerator: () => 'conflict-local',
    );

    await expectLater(
      service.createInstance(
        name: '冲突实例',
        tag: _tag,
        pythonSelection: 'managed:3.11',
        port: 20480,
      ),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('20480'),
        ),
      ),
    );
  });

  test('updateInstanceSource 切换 Python 版本并重建虚拟环境', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(client: _fakeGitHub(requests: [])),
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
    );
    final profile = InstanceProfile(
      id: 'local-1',
      name: 'test',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: _tag,
        sourceDir: p.join(temp.path, 'sources', _tag),
        instanceDir: p.join(temp.path, 'instances', 'local-1'),
        port: 20480,
        python: 'managed:3.11',
      ),
    );
    await Directory(profile.local!.sourceDir).create(recursive: true);
    final paths = LocalInstancePaths(profile.local!);
    final marker = File(p.join(paths.venvDirectory, 'old-marker'));
    await marker.parent.create(recursive: true);
    await marker.writeAsString('old');

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: _tag,
      pythonSelection: 'managed:3.10',
    );

    expect(result.profile.local?.python, 'managed:3.10');
    expect(result.profile.local?.tag, _tag);
    expect(runtimeManager.calls, hasLength(1));
    expect(runtimeManager.calls.single.config.python, 'managed:3.10');
    expect(runtimeManager.calls.single.venvExisted, isFalse);
    expect(marker.existsSync(), isFalse);
  });

  test('createInstance 发布成品模式跳过源码下载并记录运行文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final requests = <Uri>[];
    final releaseAssets = _FakeReleaseAssets();
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeGitHub(requests: requests),
      ),
      releaseAssetRepository: releaseAssets,
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20490,
      idGenerator: () => 'release-id',
      isWindows: false,
    );
    final progress = <LocalDeploymentProgress>[];

    final creation = await service.createInstance(
      name: '   ',
      tag: _tag,
      pythonSelection: '',
      runtimeMode: LocalRuntimeMode.release,
      onProgress: progress.add,
    );

    final config = creation.profile.local!;
    expect(creation.profile.id, 'release-id');
    expect(creation.profile.name, 'OlivOS $_tag');
    expect(config.runtimeMode, LocalRuntimeMode.release);
    expect(config.isRelease, isTrue);
    expect(config.sourceDir, '');
    expect(config.tag, _tag);
    expect(config.port, 20490);
    expect(config.executablePath, isNotNull);
    expect(File(config.executablePath!).existsSync(), isTrue);
    expect(
      File(LocalInstancePaths(config).releaseMetadataPath).existsSync(),
      isTrue,
    );
    expect(creation.snapshot, isNull);
    expect(creation.releaseExecutable?.assetName, 'OlivOS-Linux.zip');
    expect(creation.password.length, greaterThanOrEqualTo(24));
    expect(requests, isEmpty);
    expect(releaseAssets.calls, [_tag]);
    expect(progress.last.isComplete, isTrue);
  });

  test('requiresDeployment 发布成品检查可执行文件与 metadata tag', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = _releasePaths(temp, 'release-check');
    final profile = InstanceProfile(
      id: 'release-check',
      name: '发布成品',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: _tag,
        sourceDir: '',
        instanceDir: p.join(temp.path, 'instances', 'release-check'),
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: paths.releaseExecutablePath(isWindows: false),
      ),
    );
    final service = LocalInstanceService(isWindows: false);

    expect(await service.requiresDeployment(profile), isTrue);

    await Directory(p.dirname(paths.releaseExecutablePath(isWindows: false)))
        .create(recursive: true);
    await File(paths.releaseExecutablePath(isWindows: false))
        .writeAsString('fake');
    expect(await service.requiresDeployment(profile), isTrue);

    await File(paths.releaseMetadataPath)
        .writeAsString(jsonEncode({'tag': _tag}));
    expect(await service.requiresDeployment(profile), isFalse);

    await File(paths.releaseMetadataPath)
        .writeAsString(jsonEncode({'tag': 'other-tag'}));
    expect(await service.requiresDeployment(profile), isTrue);

    await File(paths.releaseMetadataPath).writeAsString('{broken');
    expect(await service.requiresDeployment(profile), isTrue);
  });

  test('startInstance 发布成品只下载并启动，不准备 Python 环境', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final releaseAssets = _FakeReleaseAssets();
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      releaseAssetRepository: releaseAssets,
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      isWindows: false,
    );
    final instanceDir = p.join(temp.path, 'instances', 'release-start');
    final profile = InstanceProfile(
      id: 'release-start',
      name: '发布成品',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: _tag,
        sourceDir: '',
        instanceDir: instanceDir,
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
      ),
    );
    final progress = <LocalDeploymentProgress>[];

    await service.startInstance(
      profile: profile,
      password: 'secret-password',
      language: 'zh-CN',
      onProgress: progress.add,
    );

    expect(releaseAssets.calls, [_tag]);
    expect(runtimeManager.calls, isEmpty);
    expect(runtime.starts, hasLength(1));
    expect(runtime.starts.single.pythonExecutable, '');
    expect(runtime.starts.single.language, 'zh-CN');
    expect(runtime.starts.single.password, 'secret-password');
    final startPatchConfig = jsonDecode(
      await File(LocalInstancePaths(profile.local!).patchConfPath)
          .readAsString(),
    ) as Map<String, dynamic>;
    expect((startPatchConfig['system'] as Map)['language'], 'zh-CN');
    expect(
      ((startPatchConfig['system'] as Map)['name'] as String).isNotEmpty,
      isTrue,
    );
    expect(
      runtime.starts.single.profile.local!.executablePath,
      _releasePaths(
        temp,
        'release-start',
      ).releaseExecutablePath(isWindows: false),
    );
    expect(progress.last.isComplete, isTrue);
    expect(progress.last.steps.map((step) => step.step).toList(), [
      LocalDeploymentStep.downloadRelease,
      LocalDeploymentStep.startInstance,
    ]);
  });

  test('发布成品模式拒绝包管理与环境重建', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final service = LocalInstanceService(isWindows: false);
    final profile = InstanceProfile(
      id: 'release-guard',
      name: '发布成品',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: _tag,
        sourceDir: '',
        instanceDir: p.join(temp.path, 'instances', 'release-guard'),
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
      ),
    );

    Future<void> expectRejected(Future<Object?> Function() action) async {
      await expectLater(
        action(),
        throwsA(
          isA<LocalInstanceException>().having(
            (error) => error.message,
            'message',
            contains('发布成品'),
          ),
        ),
      );
    }

    await expectRejected(() => service.listPackages(profile));
    await expectRejected(() => service.exportRequirements(profile));
    await expectRejected(() => service.installPackage(profile, 'requests'));
    await expectRejected(() => service.upgradePackage(profile, 'requests'));
    await expectRejected(() => service.uninstallPackage(profile, 'requests'));
    await expectRejected(() => service.venvSizeBytes(profile));
    await expectRejected(() => service.rebuildEnvironment(profile));
  });

  test('updateInstanceSource 源码切换到发布成品清理旧运行文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final releaseAssets = _FakeReleaseAssets();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      releaseAssetRepository: releaseAssets,
      sourceRepository: SourceRepository(client: _fakeGitHub(requests: [])),
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      isWindows: false,
    );
    final instanceDir = p.join(temp.path, 'instances', 'switch-release');
    final oldConfig = LocalInstanceConfig(
      tag: _tag,
      sourceDir: p.join(temp.path, 'sources', _tag),
      instanceDir: instanceDir,
      port: 20480,
      python: 'managed:3.11',
    );
    final oldPaths = LocalInstancePaths(oldConfig);
    final profile = InstanceProfile(
      id: 'switch-release',
      name: '切换实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: oldConfig,
    );
    await Directory(oldPaths.venvDirectory).create(recursive: true);
    await File(p.join(oldPaths.venvDirectory, 'marker')).writeAsString('venv');
    await File(oldPaths.bootstrapScriptPath).writeAsString('bootstrap');
    final dataFile = File(p.join(oldPaths.dataDirectory, 'keep.txt'));
    await dataFile.parent.create(recursive: true);
    await dataFile.writeAsString('keep');

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: _tag,
      runtimeMode: LocalRuntimeMode.release,
    );

    final newConfig = result.profile.local!;
    expect(newConfig.runtimeMode, LocalRuntimeMode.release);
    expect(newConfig.sourceDir, '');
    expect(newConfig.executablePath, isNotNull);
    expect(File(newConfig.executablePath!).existsSync(), isTrue);
    expect(result.snapshot, isNull);
    expect(result.releaseExecutable, isNotNull);
    expect(result.wasRunning, isFalse);
    expect(Directory(oldPaths.venvDirectory).existsSync(), isFalse);
    expect(File(oldPaths.bootstrapScriptPath).existsSync(), isFalse);
    expect(dataFile.readAsStringSync(), 'keep');
    expect(releaseAssets.calls, [_tag]);
  });

  test('updateInstanceSource 发布成品切换源码清理 runtime 与 _MEI 目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(client: _fakeGitHub(requests: [])),
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      isWindows: false,
    );
    final instanceDir = p.join(temp.path, 'instances', 'switch-source');
    final oldConfig = LocalInstanceConfig(
      tag: _tag,
      sourceDir: '',
      instanceDir: instanceDir,
      port: 20480,
      runtimeMode: LocalRuntimeMode.release,
      executablePath: p.join(instanceDir, 'runtime', 'OlivOS'),
    );
    final oldPaths = LocalInstancePaths(oldConfig);
    final profile = InstanceProfile(
      id: 'switch-source',
      name: '切换实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: oldConfig,
    );
    await Directory(p.dirname(oldConfig.executablePath!))
        .create(recursive: true);
    await File(oldConfig.executablePath!).writeAsString('old-exe');
    await File(oldPaths.releaseMetadataPath).writeAsString('{}');
    final meiDir = Directory(p.join(oldPaths.dataDirectory, '_MEIold'));
    await meiDir.create(recursive: true);
    await File(p.join(meiDir.path, 'x')).writeAsString('x');
    final dataFile = File(p.join(oldPaths.dataDirectory, 'keep.txt'));
    await dataFile.writeAsString('keep');
    runtime.states['switch-source'] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: _tag,
      pythonSelection: 'managed:3.12',
      runtimeMode: LocalRuntimeMode.source,
    );

    final newConfig = result.profile.local!;
    expect(newConfig.runtimeMode, LocalRuntimeMode.source);
    expect(newConfig.isRelease, isFalse);
    expect(newConfig.sourceDir, p.join(temp.path, 'sources', _tag));
    expect(newConfig.python, 'managed:3.12');
    expect(newConfig.executablePath, isNull);
    expect(result.snapshot?.tag, _tag);
    expect(result.releaseExecutable, isNull);
    expect(result.wasRunning, isTrue);
    expect(runtime.stops, ['switch-source']);
    expect(runtimeManager.calls, hasLength(1));
    expect(
      runtimeManager.calls.single.config.runtimeMode,
      LocalRuntimeMode.source,
    );
    expect(Directory(oldPaths.runtimeDirectory).existsSync(), isFalse);
    expect(meiDir.existsSync(), isFalse);
    expect(dataFile.readAsStringSync(), 'keep');
  });

  test('updateInstanceSource 发布成品切换失败时保留旧运行文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final releaseAssets = _FakeReleaseAssets(failMessage: 'download failed');
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      releaseAssetRepository: releaseAssets,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      isWindows: false,
    );
    final paths = _releasePaths(temp, 'switch-fail');
    final profile = InstanceProfile(
      id: 'switch-fail',
      name: '切换实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'old-tag',
        sourceDir: '',
        instanceDir: p.join(temp.path, 'instances', 'switch-fail'),
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: paths.releaseExecutablePath(isWindows: false),
      ),
    );
    await Directory(p.dirname(profile.local!.executablePath!))
        .create(recursive: true);
    await File(profile.local!.executablePath!).writeAsString('old-exe');
    await File(paths.releaseMetadataPath)
        .writeAsString(jsonEncode({'tag': 'old-tag'}));
    runtime.states['switch-fail'] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );

    await expectLater(
      service.updateInstanceSource(
        profile: profile,
        tag: _tag,
        runtimeMode: LocalRuntimeMode.release,
      ),
      throwsA(isA<ReleaseAssetException>()),
    );

    expect(
      await File(profile.local!.executablePath!).readAsString(),
      'old-exe',
    );
    expect(
      jsonDecode(await File(paths.releaseMetadataPath).readAsString())['tag'],
      'old-tag',
    );
    expect(runtime.stops, isEmpty);
  });

  test('updateInstanceSource 发布成品原地更新时先停止运行中的实例', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final releaseAssets = _FakeReleaseAssets();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      releaseAssetRepository: releaseAssets,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      isWindows: false,
    );
    final paths = _releasePaths(temp, 'switch-inplace');
    final profile = InstanceProfile(
      id: 'switch-inplace',
      name: '释放成品',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'old-tag',
        sourceDir: '',
        instanceDir: p.join(temp.path, 'instances', 'switch-inplace'),
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: paths.releaseExecutablePath(isWindows: false),
      ),
    );
    await Directory(p.dirname(profile.local!.executablePath!))
        .create(recursive: true);
    await File(profile.local!.executablePath!).writeAsString('old-exe');
    final events = <String>[];
    releaseAssets.onInstall = () => events.add('install');
    runtime.onStop = (id) => events.add('stop:$id');
    runtime.states['switch-inplace'] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: _tag,
      runtimeMode: LocalRuntimeMode.release,
    );

    expect(result.wasRunning, isTrue);
    expect(runtime.stops, ['switch-inplace']);
    expect(events, ['stop:switch-inplace', 'install']);
    expect(
      File(profile.local!.executablePath!).readAsStringSync(),
      'release-$_tag',
    );
    expect(result.profile.local!.tag, _tag);
    expect(
      await File(paths.releaseExecutablePath(isWindows: false)).readAsString(),
      'release-$_tag',
    );
  });

  test('Android 完整版允许切换任意版本且保持内置 Python 环境', () async {
    const androidTag = '1.0.8-beta.11';
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeGitHub(requests: [], tag: androidTag),
      ),
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      isWindows: false,
      androidRuntimeOverride: true,
    );
    final instanceDir = p.join(temp.path, 'instances', 'android-1');
    final profile = InstanceProfile(
      id: 'android-1',
      name: 'Android 实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: _tag,
        sourceDir: p.join(temp.path, 'sources', 'old-tag'),
        instanceDir: instanceDir,
        port: 20480,
        python: 'managed:3.11',
      ),
    );
    await Directory(profile.local!.sourceDir).create(recursive: true);
    runtime.states['android-1'] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );
    final progress = <LocalDeploymentProgress>[];

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: androidTag,
      pythonSelection: 'managed:3.10',
      runtimeMode: LocalRuntimeMode.source,
      onProgress: progress.add,
    );

    expect(result.profile.local?.tag, androidTag);
    expect(
      result.profile.local?.sourceDir,
      p.join(temp.path, 'sources', androidTag),
    );
    expect(result.profile.local?.python, 'managed:3.11');
    expect(result.profile.local?.runtimeMode, LocalRuntimeMode.source);
    expect(result.snapshot?.tag, androidTag);
    expect(result.wasRunning, isTrue);
    expect(runtime.stops, ['android-1']);
    expect(runtimeManager.calls, isEmpty);
    expect(progress.last.isComplete, isTrue);
    expect(progress.last.steps.map((step) => step.step).toList(), [
      LocalDeploymentStep.downloadSource,
    ]);

    await expectLater(
      service.updateInstanceSource(
        profile: profile,
        tag: _tag,
        runtimeMode: LocalRuntimeMode.release,
      ),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('仅支持源码方式'),
        ),
      ),
    );
    await expectLater(
      service.listPackages(profile),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('内置固定依赖环境'),
        ),
      ),
    );
  });

  test('Android 完整版创建实例忽略自定义目录并强制默认实例目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      sourceRepository: SourceRepository(
        client: _fakeGitHub(requests: [], tag: _tag),
      ),
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20480,
      idGenerator: () => 'android-id',
      isWindows: false,
      androidRuntimeOverride: true,
    );
    final creation = await service.createInstance(
      name: 'Android 实例',
      tag: _tag,
      pythonSelection: 'managed:3.11',
      instanceDir: p.join(temp.path, 'custom-dir'),
    );
    expect(
      creation.profile.local?.instanceDir,
      p.join(temp.path, 'instances', 'android-id'),
    );
  });

  test('localDirectoryCustomizationSupported 在 Android 完整版关闭目录自定义', () {
    expect(localDirectoryCustomizationSupported(androidRuntime: true), isFalse);
    expect(localDirectoryCustomizationSupported(androidRuntime: false), isTrue);
  });

  test('createInstance 支持 main 滚动版本并拒绝发布成品模式', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-main-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = _testDirectories(temp);
    final requests = <Uri>[];
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeRollingGitHub(
          requests: requests,
          headSha: () => _rollingA,
        ),
      ),
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20490,
      idGenerator: () => 'main-id',
    );

    final creation = await service.createInstance(
      name: '   ',
      tag: 'main',
      pythonSelection: 'managed:3.11',
    );
    final local = creation.profile.local!;
    expect(creation.profile.name, 'OlivOS main');
    expect(local.tag, 'main');
    expect(local.commitSha, _rollingA);
    expect(local.isRollingVersion, isTrue);
    expect(local.sourceDir, p.join(temp.path, 'sources', 'main@$_rollingA'));
    expect(creation.snapshot?.tag, 'main');
    expect(creation.snapshot?.commitSha, _rollingA);
    expect(
      Directory(p.join(temp.path, 'sources', 'main@$_rollingA')).existsSync(),
      isTrue,
    );

    await expectLater(
      service.createInstance(
        name: 'release-main',
        tag: 'main',
        pythonSelection: '',
        runtimeMode: LocalRuntimeMode.release,
      ),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('仅支持源码运行方式'),
        ),
      ),
    );
  });

  test('updateInstanceSource main 同 commit 短路且不打断运行实例', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-main-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = _testDirectories(temp);
    final requests = <Uri>[];
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeRollingGitHub(
          requests: requests,
          headSha: () => _rollingA,
        ),
      ),
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20490,
      idGenerator: () => 'main-id',
    );
    final creation = await service.createInstance(
      name: 'main',
      tag: 'main',
      pythonSelection: 'managed:3.11',
    );
    final profile = creation.profile;
    runtime.states[profile.id] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );
    requests.clear();

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: 'main',
      pythonSelection: 'managed:3.11',
    );

    expect(result.unchanged, isTrue);
    expect(result.snapshot, isNull);
    expect(result.profile.local?.commitSha, _rollingA);
    expect(runtime.stops, isEmpty);
    expect(runtimeManager.calls, isEmpty);
    expect(requests.every((uri) => uri.path.endsWith('/commits/main')), isTrue);
    expect(requests.any((uri) => uri.path.endsWith('.zip')), isFalse);
  });

  test('updateInstanceSource main 更新到新 commit 并清理环境重建', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-main-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = _testDirectories(temp);
    final requests = <Uri>[];
    var head = _rollingA;
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeRollingGitHub(requests: requests, headSha: () => head),
      ),
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20490,
      idGenerator: () => 'main-id',
    );
    final creation = await service.createInstance(
      name: 'main',
      tag: 'main',
      pythonSelection: 'managed:3.11',
    );
    final profile = creation.profile;
    runtime.states[profile.id] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );
    head = _rollingB;

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: 'main',
      pythonSelection: 'managed:3.11',
    );

    expect(result.unchanged, isFalse);
    expect(result.wasRunning, isTrue);
    expect(result.profile.local?.tag, 'main');
    expect(result.profile.local?.commitSha, _rollingB);
    expect(
      result.profile.local?.sourceDir,
      p.join(temp.path, 'sources', 'main@$_rollingB'),
    );
    expect(result.snapshot?.commitSha, _rollingB);
    expect(runtime.stops, [profile.id]);
    expect(runtimeManager.calls, hasLength(1));
    expect(
      runtimeManager.calls.single.config.sourceDir,
      p.join(temp.path, 'sources', 'main@$_rollingB'),
    );
  });

  test('updateInstanceSource main 同 commit 修改 Python 不重复下载源码', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-main-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = _testDirectories(temp);
    final requests = <Uri>[];
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _RecordingRuntime();
    addTearDown(runtime.dispose);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeRollingGitHub(
          requests: requests,
          headSha: () => _rollingA,
        ),
      ),
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => directories,
      portAllocator: () async => 20490,
      idGenerator: () => 'main-id',
    );
    final creation = await service.createInstance(
      name: 'main',
      tag: 'main',
      pythonSelection: 'managed:3.11',
    );
    final profile = creation.profile;
    runtime.states[profile.id] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );
    requests.clear();

    final result = await service.updateInstanceSource(
      profile: profile,
      tag: 'main',
      pythonSelection: 'managed:3.10',
    );

    expect(result.unchanged, isFalse);
    expect(result.profile.local?.commitSha, _rollingA);
    expect(result.profile.local?.python, 'managed:3.10');
    expect(result.profile.local?.sourceDir, profile.local?.sourceDir);
    expect(runtime.stops, [profile.id]);
    expect(runtimeManager.calls, hasLength(1));
    expect(runtimeManager.calls.single.config.python, 'managed:3.10');
    expect(requests.any((uri) => uri.path.endsWith('.zip')), isFalse);
  });

  test(
    'updateInstanceSource 从 main 切回 tag 清空 commitSha 并拒绝 release+main',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'olivos-service-main-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final settingsStore = SettingsStore(dataDirectory: temp);
      final directories = _testDirectories(temp);
      final runtimeManager = _RecordingRuntimeManager();
      final runtime = _RecordingRuntime();
      addTearDown(runtime.dispose);
      final requests = <Uri>[];
      final service = LocalInstanceService(
        settingsStore: settingsStore,
        sourceRepository: SourceRepository(
          client: _fakeGitHub(requests: requests),
        ),
        runtimeManager: runtimeManager,
        instanceRuntime: runtime,
        directoriesResolver: (_) async => directories,
      );
      final profile = InstanceProfile(
        id: 'main-1',
        name: 'main',
        baseUrl: 'http://127.0.0.1:20480',
        kind: InstanceKind.local,
        local: LocalInstanceConfig(
          tag: 'main',
          commitSha: _rollingA,
          sourceDir: p.join(temp.path, 'sources', 'main@$_rollingA'),
          instanceDir: p.join(temp.path, 'instances', 'main-1'),
          port: 20480,
          python: 'managed:3.11',
        ),
      );
      await Directory(profile.local!.sourceDir).create(recursive: true);

      final result = await service.updateInstanceSource(
        profile: profile,
        tag: _tag,
        pythonSelection: 'managed:3.11',
      );
      expect(result.profile.local?.tag, _tag);
      expect(result.profile.local?.commitSha, isNull);
      expect(
        result.profile.local?.sourceDir,
        p.join(temp.path, 'sources', _tag),
      );

      await expectLater(
        service.updateInstanceSource(
          profile: result.profile,
          tag: 'main',
          runtimeMode: LocalRuntimeMode.release,
        ),
        throwsA(
          isA<LocalInstanceException>().having(
            (error) => error.message,
            'message',
            contains('仅支持源码运行方式'),
          ),
        ),
      );
    },
  );

  test('cleanupRollingSnapshots 保留被引用快照并删除未引用旧快照', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-service-main-');
    addTearDown(() => temp.delete(recursive: true));
    final settingsStore = SettingsStore(dataDirectory: temp);
    final directories = _testDirectories(temp);
    final service = LocalInstanceService(
      settingsStore: settingsStore,
      sourceRepository: SourceRepository(
        client: _fakeRollingGitHub(requests: [], headSha: () => _rollingA),
      ),
      directoriesResolver: (_) async => directories,
    );
    final keepDir = p.join(directories.sources.path, 'main@$_rollingA');
    final oldDir = p.join(directories.sources.path, 'main@$_rollingB');
    for (final dir in [keepDir, oldDir]) {
      Directory(dir).createSync(recursive: true);
      final name = p.basename(dir);
      final metadata = File(
        p.join(
          directories.sources.path,
          '.metadata',
          '${Uri.encodeComponent(name)}.json',
        ),
      );
      metadata.parent.createSync(recursive: true);
      metadata.writeAsStringSync(
        jsonEncode({
          'verifiedAt': DateTime.now()
              .toUtc()
              .subtract(const Duration(hours: 2))
              .toIso8601String(),
        }),
      );
    }
    final profile = InstanceProfile(
      id: 'main-1',
      name: 'main',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'main',
        commitSha: _rollingA,
        sourceDir: keepDir,
        instanceDir: p.join(temp.path, 'instances', 'main-1'),
        port: 20480,
      ),
    );

    await service.cleanupRollingSnapshots(
      profiles: [profile],
      keepDirectory: keepDir,
    );

    expect(Directory(keepDir).existsSync(), isTrue);
    expect(Directory(oldDir).existsSync(), isFalse);
  });
}
