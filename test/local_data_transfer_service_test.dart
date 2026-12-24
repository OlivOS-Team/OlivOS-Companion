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
import 'package:olivos_companion/data/local_data_archive.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/local_runtime.dart';
import 'package:olivos_companion/data/local_webui_auth.dart';
import 'package:olivos_companion/data/release_assets.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

const _tag = '1.0.8-beta.10';

class _MemoryRuntime implements LocalInstanceRuntimeContract {
  final states = <String, LocalInstanceState>{};

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream =>
      const Stream.empty();

  @override
  LocalInstanceState stateOf(String id) =>
      states[id] ?? LocalInstanceState.stopped;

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
  Future<void> stop(String id) async {
    states[id] = LocalInstanceState.stopped;
  }

  @override
  Future<void> stopAll() async {}

  @override
  Future<void> dispose() async {}
}

class _RecordingRuntimeManager extends LocalRuntimeManager {
  _RecordingRuntimeManager()
    : super(
        isWindows: false,
        isMacOS: false,
        abi: Abi.linuxX64,
        uvExecutableOverride: '/fake/uv',
      );

  final calls = <LocalInstanceConfig>[];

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
    calls.add(config);
    final python = File(paths.pythonExecutable(isWindows: false));
    await python.parent.create(recursive: true);
    await python.writeAsString('');
    return python.path;
  }
}

class _FakeReleaseAssets extends ReleaseAssetRepository {
  _FakeReleaseAssets({this.failMessage})
    : super(isWindows: false, isMacOS: false, abi: Abi.linuxX64);

  final String? failMessage;
  final calls = <String>[];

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

String _blobSha(List<int> bytes) {
  final header = utf8.encode('blob ${bytes.length}\u0000');
  return sha1.convert(<int>[...header, ...bytes]).toString();
}

MockClient _fakeSourceGitHub({List<Uri>? requests, bool fail = false}) {
  const files = <String, String>{'OlivOS/core.py': 'ok'};
  final archive = Archive();
  files.forEach((path, content) {
    archive.add(ArchiveFile.bytes('OlivOS-$_tag/$path', utf8.encode(content)));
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
    requests?.add(request.url);
    final url = request.url;
    if (fail) return http.Response('not found', 404);
    if (url.host == 'api.github.com') {
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/ref/tags/$_tag') {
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
    if (url.toString().endsWith('/archive/refs/tags/$_tag.zip')) {
      return http.Response.bytes(zip, 200);
    }
    return http.Response('not found', 404);
  });
}

Future<String> _writeArchive(
  Directory temp,
  String name, {
  String? tag = _tag,
  String? commitSha,
  String runtimeMode = 'source',
  String? instanceName = '数据包实例',
  Map<String, String> files = const {},
}) async {
  final manifest = <String, Object?>{
    'format': localInstanceArchiveFormat,
    'version': localInstanceArchiveVersion,
    'createdAt': '2026-12-21T00:00:00Z',
    'instanceName': instanceName,
    'tag': tag,
    'commitSha': ?commitSha,
    'runtimeMode': runtimeMode,
    'includedRoots': ['conf', 'plugin', 'data'],
    'excludedPaths': <String>[],
  };
  final path = p.join(temp.path, name);
  final output = OutputFileStream(path);
  final encoder = ZipEncoder();
  encoder.startEncode(output);
  encoder.add(
    ArchiveFile.bytes(
      localInstanceArchiveManifestName,
      utf8.encode(jsonEncode(manifest)),
    ),
  );
  for (final entry in files.entries) {
    encoder.add(ArchiveFile.bytes(entry.key, utf8.encode(entry.value)));
  }
  encoder.endEncode();
  output.closeSync();
  return path;
}

LocalDirectories _directories(Directory temp) {
  return LocalDirectories(
    root: temp,
    sources: Directory(p.join(temp.path, 'sources')),
    instances: Directory(p.join(temp.path, 'instances')),
    runtimes: Directory(p.join(temp.path, 'runtimes')),
    cache: Directory(p.join(temp.path, 'cache')),
  );
}

void main() {
  test('exportInstanceData 导出运行数据并拒绝运行中的实例', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final instanceDir = p.join(temp.path, 'instances', 'local-1');
    final dataDir = p.join(instanceDir, 'data');
    await Directory(p.join(dataDir, 'conf')).create(recursive: true);
    await File(p.join(dataDir, 'conf', 'config.json')).writeAsString('{}');
    await Directory(p.join(dataDir, 'plugin', 'conf')).create(recursive: true);
    await File(p.join(dataDir, 'plugin', 'conf', 'UserConfAll.db'))
        .writeAsString('db');
    final profile = InstanceProfile(
      id: 'local-1',
      name: '导出测试',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: _tag,
        sourceDir: '/src',
        instanceDir: instanceDir,
        port: 20480,
      ),
    );
    final runtime = _MemoryRuntime();
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      instanceRuntime: runtime,
      directoriesResolver: (_) async => _directories(temp),
      isWindows: false,
    );
    final destination = p.join(temp.path, 'out', 'export.zip');
    final progress = <LocalDeploymentProgress>[];
    final saved = await service.exportInstanceData(
      profile: profile,
      destinationPath: destination,
      appVersion: '0.9.0',
      onProgress: progress.add,
    );
    expect(saved, p.normalize(p.absolute(destination)));
    expect(File(destination).existsSync(), isTrue);
    expect(progress.last.isComplete, isTrue);
    final info = await service.inspectInstanceDataArchive(destination);
    expect(info.fileCount, 2);
    expect(info.files, contains('conf/config.json'));
    expect(info.files, contains('plugin/conf/UserConfAll.db'));
    expect(info.manifest.appVersion, '0.9.0');

    runtime.states['local-1'] = LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );
    await expectLater(
      service.exportInstanceData(
        profile: profile,
        destinationPath: p.join(temp.path, 'out', 'blocked.zip'),
      ),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('停止'),
        ),
      ),
    );
    expect(File(p.join(temp.path, 'out', 'blocked.zip')).existsSync(), isFalse);

    await expectLater(
      service.exportInstanceData(
        profile: const InstanceProfile(
          id: 'remote',
          name: 'remote',
          baseUrl: 'http://127.0.0.1:20480',
        ),
        destinationPath: p.join(temp.path, 'out', 'remote.zip'),
      ),
      throwsA(isA<LocalInstanceException>()),
    );
  });

  test('importInstanceData 源码模式恢复数据、重置认证并准备源码快照', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archivePath = await _writeArchive(
      temp,
      'data.zip',
      files: {
        'conf/config.json': '{"restored":true}',
        'conf/webui_auth.json': 'old-auth',
        'plugin/conf/UserConfAll.db': 'db-content',
        'data/images/pic.png': 'png-bytes',
        'data/webui/listen.json': '{}',
      },
    );
    final requests = <Uri>[];
    final runtimeManager = _RecordingRuntimeManager();
    final runtime = _MemoryRuntime();
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      sourceRepository: SourceRepository(
        client: _fakeSourceGitHub(requests: requests),
      ),
      runtimeManager: runtimeManager,
      instanceRuntime: runtime,
      directoriesResolver: (_) async => _directories(temp),
      portAllocator: () async => 20495,
      idGenerator: () => 'generated-id',
      isWindows: false,
    );
    final targetDir = p.join(temp.path, 'instances', 'import-1');
    final progress = <LocalDeploymentProgress>[];

    final creation = await service.importInstanceData(
      archivePath: archivePath,
      instanceId: 'import-1',
      name: '  导入实例  ',
      tag: _tag,
      port: 20500,
      instanceDir: targetDir,
      onProgress: progress.add,
    );

    final profile = creation.profile;
    final config = profile.local!;
    expect(profile.id, 'import-1');
    expect(profile.name, '导入实例');
    expect(profile.baseUrl, 'http://127.0.0.1:20500');
    expect(profile.autoLogin, isTrue);
    expect(config.runtimeMode, LocalRuntimeMode.source);
    expect(config.tag, _tag);
    expect(config.sourceDir, p.join(temp.path, 'sources', _tag));
    expect(config.instanceDir, p.normalize(p.absolute(targetDir)));
    expect(config.python, LocalInstanceConfig.defaultPython);
    expect(config.executablePath, isNull);
    expect(creation.snapshot?.commitSha, 'commit-sha');
    expect(creation.releaseExecutable, isNull);
    expect(creation.password.length, greaterThanOrEqualTo(24));
    expect(requests, isNotEmpty);
    expect(runtimeManager.calls, isEmpty);

    final restoredConfig = jsonDecode(
      await File(p.join(targetDir, 'data', 'conf', 'config.json'))
          .readAsString(),
    ) as Map<String, dynamic>;
    expect(restoredConfig['restored'], isTrue);
    expect(
      (((restoredConfig['models'] as Map)['OlivOS_webUI'] as Map)['server']
          as Map)['port'],
      20500,
    );
    expect(
      await File(p.join(targetDir, 'data', 'plugin', 'conf', 'UserConfAll.db'))
          .readAsString(),
      'db-content',
    );
    expect(
      await File(p.join(targetDir, 'data', 'data', 'images', 'pic.png'))
          .readAsString(),
      'png-bytes',
    );
    expect(
      File(p.join(targetDir, 'data', 'data', 'webui', 'listen.json'))
          .existsSync(),
      isFalse,
    );
    final authPath = LocalInstancePaths(config).authPath;
    final authRecord = jsonDecode(await File(authPath).readAsString());
    expect(
      LocalWebUiAuth.verifyPassword(creation.password, authRecord),
      isTrue,
    );
    expect(
      await File(p.join(targetDir, 'data', 'conf', 'webui_auth.json'))
          .readAsString(),
      isNot('old-auth'),
    );
    expect(
      Directory(targetDir)
          .listSync()
          .where((entity) => p.basename(entity.path).startsWith('.import-')),
      isEmpty,
    );
    expect(progress.last.isComplete, isTrue);
    expect(progress.last.steps.map((step) => step.step).toList(), [
      LocalDeploymentStep.importData,
      LocalDeploymentStep.downloadSource,
    ]);

    await expectLater(
      service.importInstanceData(
        archivePath: archivePath,
        instanceId: 'import-2',
        name: '重复',
        tag: _tag,
        instanceDir: targetDir,
      ),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('不是空目录'),
        ),
      ),
    );
    final restoredConfigAfterRetry = jsonDecode(
      await File(p.join(targetDir, 'data', 'conf', 'config.json'))
          .readAsString(),
    ) as Map<String, dynamic>;
    expect(restoredConfigAfterRetry['restored'], isTrue);
    expect(
      (((restoredConfigAfterRetry['models'] as Map)['OlivOS_webUI']
              as Map)['server']
          as Map)['port'],
      20500,
    );
  });

  test('importInstanceData 沿用导入 config.json 中显式配置的 WebUI 端口', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archivePath = await _writeArchive(
      temp,
      'configured-port.zip',
      tag: _tag,
      files: {
        'conf/config.json': '{"models":{"OlivOS_webUI":{"server":{"host":"0.0.0.0","port":20505}}}}',
      },
    );
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      sourceRepository: SourceRepository(client: _fakeSourceGitHub()),
      instanceRuntime: _MemoryRuntime(),
      directoriesResolver: (_) async => _directories(temp),
      portAllocator: () async => 20495,
      idGenerator: () => 'config-port-id',
      isWindows: false,
    );

    final creation = await service.importInstanceData(
      archivePath: archivePath,
      runtimeMode: null,
    );

    expect(creation.profile.local?.port, 20505);
    expect(creation.profile.baseUrl, 'http://127.0.0.1:20505');
    final patch = jsonDecode(
      await File(LocalInstancePaths(creation.profile.local!).patchConfPath)
          .readAsString(),
    ) as Map<String, dynamic>;
    final server =
        (((patch['models'] as Map)['OlivOS_webUI'] as Map)['server'] as Map);
    expect(server['port'], 20505);
    expect(server['host'], '0.0.0.0');
  });

  test('importInstanceData 使用清单默认值并在目标目录为非空文件时拒绝', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archivePath = await _writeArchive(
      temp,
      'my-package.zip',
      tag: _tag,
      instanceName: null,
      files: {'conf/config.json': '{}'},
    );
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      sourceRepository: SourceRepository(client: _fakeSourceGitHub()),
      instanceRuntime: _MemoryRuntime(),
      directoriesResolver: (_) async => _directories(temp),
      portAllocator: () async => 20555,
      idGenerator: () => 'auto-id',
      isWindows: false,
    );

    final creation = await service.importInstanceData(
      archivePath: archivePath,
      runtimeMode: null,
    );

    expect(creation.profile.id, 'auto-id');
    expect(creation.profile.name, 'my-package');
    expect(creation.profile.local?.port, 20555);
    expect(creation.profile.local?.tag, _tag);
    expect(creation.profile.local?.runtimeMode, LocalRuntimeMode.source);
    expect(
      creation.profile.local?.instanceDir,
      p.join(temp.path, 'instances', 'auto-id'),
    );

    final fileTarget = p.join(temp.path, 'instances', 'file-target');
    await File(fileTarget).writeAsString('not a dir');
    await expectLater(
      service.importInstanceData(
        archivePath: archivePath,
        instanceId: 'file-target',
        instanceDir: fileTarget,
      ),
      throwsA(isA<LocalInstanceException>()),
    );
  });

  test('importInstanceData 发布成品模式按清单准备 CLI 运行文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archivePath = await _writeArchive(
      temp,
      'release-data.zip',
      runtimeMode: 'release',
      files: {'conf/config.json': '{}'},
    );
    final releaseAssets = _FakeReleaseAssets();
    final requests = <Uri>[];
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      sourceRepository: SourceRepository(
        client: _fakeSourceGitHub(requests: requests),
      ),
      releaseAssetRepository: releaseAssets,
      instanceRuntime: _MemoryRuntime(),
      directoriesResolver: (_) async => _directories(temp),
      portAllocator: () async => 20560,
      isWindows: false,
    );
    final targetDir = p.join(temp.path, 'instances', 'release-import');
    final progress = <LocalDeploymentProgress>[];

    final creation = await service.importInstanceData(
      archivePath: archivePath,
      instanceId: 'release-import',
      instanceDir: targetDir,
      onProgress: progress.add,
    );

    final config = creation.profile.local!;
    expect(config.runtimeMode, LocalRuntimeMode.release);
    expect(config.isRelease, isTrue);
    expect(config.sourceDir, '');
    expect(config.tag, _tag);
    expect(config.executablePath, p.join(targetDir, 'runtime', 'OlivOS'));
    expect(File(config.executablePath!).readAsStringSync(), 'release-$_tag');
    expect(creation.snapshot, isNull);
    expect(creation.releaseExecutable?.tag, _tag);
    expect(releaseAssets.calls, [_tag]);
    expect(requests, isEmpty);
    expect(progress.last.isComplete, isTrue);
    expect(progress.last.steps.map((step) => step.step).toList(), [
      LocalDeploymentStep.importData,
      LocalDeploymentStep.downloadRelease,
    ]);
    final auth = jsonDecode(
      await File(LocalInstancePaths(config).authPath).readAsString(),
    );
    expect(LocalWebUiAuth.verifyPassword(creation.password, auth), isTrue);
  });

  test('importInstanceData 失败时回滚新建目录或恢复已有空目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archivePath = await _writeArchive(
      temp,
      'bad-prepare.zip',
      files: {
        'conf/config.json': '{"x":1}',
        'plugin/conf/UserConfAll.db': 'db',
      },
    );
    final failingService = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      sourceRepository: SourceRepository(client: _fakeSourceGitHub(fail: true)),
      instanceRuntime: _MemoryRuntime(),
      directoriesResolver: (_) async => _directories(temp),
      isWindows: false,
    );
    final newTarget = p.join(temp.path, 'instances', 'rollback-new');
    await expectLater(
      failingService.importInstanceData(
        archivePath: archivePath,
        instanceId: 'rollback-new',
        instanceDir: newTarget,
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(Directory(newTarget).existsSync(), isFalse);

    final existingEmpty = Directory(
      p.join(temp.path, 'instances', 'rollback-existing'),
    );
    await existingEmpty.create(recursive: true);
    await expectLater(
      failingService.importInstanceData(
        archivePath: archivePath,
        instanceId: 'rollback-existing',
        instanceDir: existingEmpty.path,
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(existingEmpty.existsSync(), isTrue);
    expect(existingEmpty.listSync(), isEmpty);

    final releaseArchive = await _writeArchive(
      temp,
      'bad-release.zip',
      runtimeMode: 'release',
      files: {'conf/config.json': '{}'},
    );
    final releaseService = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      releaseAssetRepository: _FakeReleaseAssets(
        failMessage: 'download failed',
      ),
      instanceRuntime: _MemoryRuntime(),
      directoriesResolver: (_) async => _directories(temp),
      isWindows: false,
    );
    final releaseTarget = p.join(temp.path, 'instances', 'rollback-release');
    await expectLater(
      releaseService.importInstanceData(
        archivePath: releaseArchive,
        instanceId: 'rollback-release',
        instanceDir: releaseTarget,
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(Directory(releaseTarget).existsSync(), isFalse);
  });

  test('importInstanceData 支持 main 固定导出 commit 与 latest main', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-main-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    const shaA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const shaB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const treeSha = 'main-tree';
    const files = <String, String>{'OlivOS/core.py': 'ok'};
    final archive = Archive();
    files.forEach((path, content) {
      archive.add(ArchiveFile.bytes('OlivOS-main/$path', utf8.encode(content)));
    });
    final zip = ZipEncoder().encodeBytes(archive);
    final tree = <String, dynamic>{
      'sha': treeSha,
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
    final requests = <Uri>[];
    final repository = SourceRepository(
      client: MockClient((request) async {
        requests.add(request.url);
        final url = request.url;
        if (url.host == 'api.github.com') {
          if (url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
            return http.Response(
              jsonEncode({
                'sha': shaB,
                'commit': {
                  'tree': {'sha': treeSha},
                },
              }),
              200,
            );
          }
          if (url.path == '/repos/OlivOS-Team/OlivOS/commits/$shaA') {
            return http.Response(
              jsonEncode({
                'sha': shaA,
                'commit': {
                  'tree': {'sha': treeSha},
                },
              }),
              200,
            );
          }
          if (url.path == '/repos/OlivOS-Team/OlivOS/git/trees/$treeSha') {
            return http.Response(jsonEncode(tree), 200);
          }
          return http.Response('not found', 404);
        }
        if (url.host == 'github.com' && url.path.endsWith('.zip')) {
          final name = url.pathSegments.last;
          final sha = name.substring(0, name.length - 4);
          if (sha == shaA || sha == shaB) {
            return http.Response.bytes(zip, 200);
          }
        }
        return http.Response('not found', 404);
      }),
    );
    final archivePath = await _writeArchive(
      temp,
      'main-data.zip',
      tag: 'main',
      commitSha: shaA,
      files: {'conf/config.json': '{}'},
    );
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      sourceRepository: repository,
      instanceRuntime: _MemoryRuntime(),
      directoriesResolver: (_) async => _directories(temp),
      portAllocator: () async => 20555,
      isWindows: false,
    );

    final pinned = await service.importInstanceData(
      archivePath: archivePath,
      instanceId: 'pinned-main',
    );
    expect(pinned.profile.local?.tag, 'main');
    expect(pinned.profile.local?.commitSha, shaA);
    expect(pinned.profile.local?.isRollingVersion, isTrue);
    expect(
      pinned.profile.local?.sourceDir,
      p.join(temp.path, 'sources', 'main@$shaA'),
    );
    expect(requests.any((uri) => uri.path.endsWith('/commits/$shaA')), isTrue);
    expect(requests.any((uri) => uri.path.endsWith('/commits/main')), isFalse);

    requests.clear();
    final latest = await service.importInstanceData(
      archivePath: archivePath,
      instanceId: 'latest-main',
      tag: 'main',
    );
    expect(latest.profile.local?.tag, 'main');
    expect(latest.profile.local?.commitSha, shaB);
    expect(
      latest.profile.local?.sourceDir,
      p.join(temp.path, 'sources', 'main@$shaB'),
    );
    expect(requests.any((uri) => uri.path.endsWith('/commits/main')), isTrue);

    final missingArchive = await _writeArchive(
      temp,
      'missing-main.zip',
      tag: 'main',
      commitSha: 'cccccccccccccccccccccccccccccccccccccccc',
      files: {'conf/config.json': '{}'},
    );
    final target = p.join(temp.path, 'instances', 'missing-main');
    await expectLater(
      service.importInstanceData(
        archivePath: missingArchive,
        instanceId: 'missing-main',
        instanceDir: target,
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(Directory(target).existsSync(), isFalse);
  });

  test('无效数据包与不支持的操作返回明确错误', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-transfer-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final service = LocalInstanceService(
      settingsStore: SettingsStore(dataDirectory: temp),
      instanceRuntime: _MemoryRuntime(),
      directoriesResolver: (_) async => _directories(temp),
      isWindows: false,
    );
    final invalid = p.join(temp.path, 'invalid.zip');
    await File(invalid).writeAsString('not a zip');
    await expectLater(
      service.inspectInstanceDataArchive(invalid),
      throwsA(isA<LocalInstanceException>()),
    );
    await expectLater(
      service.importInstanceData(archivePath: invalid),
      throwsA(isA<LocalInstanceException>()),
    );
    final archivePath = await _writeArchive(
      temp,
      'valid.zip',
      files: {'conf/config.json': '{}'},
    );
    await expectLater(
      service.importInstanceData(archivePath: archivePath, tag: '  '),
      throwsA(isA<LocalInstanceException>()),
    );
    await expectLater(
      service.importInstanceData(
        archivePath: archivePath,
        tag: _tag,
        port: 70000,
      ),
      throwsA(isA<LocalInstanceException>()),
    );
  });
}
