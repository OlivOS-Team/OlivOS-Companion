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
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_runtime.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

const _tag = '1.0.8-beta.10';

String _blobSha(List<int> bytes) {
  final header = utf8.encode('blob ${bytes.length}\u0000');
  return sha1.convert(<int>[...header, ...bytes]).toString();
}

MockClient _fakeGitHub({required List<Uri> requests}) {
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
    requests.add(request.url);
    final url = request.url;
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
  }) async {}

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

void main() {
  test('findAvailableLocalPort 跳过被占用端口', () async {
    final port = await findAvailableLocalPort(
      startPort: 20480,
      isAvailable: (candidate) async => candidate == 20482,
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
    expect(creation.snapshot.commitSha, 'commit-sha');
    expect(Directory(p.join(temp.path, 'sources', _tag)).existsSync(), isTrue);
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
}
