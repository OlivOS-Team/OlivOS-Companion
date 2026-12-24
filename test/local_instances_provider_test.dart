import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/local_webui_config.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/state/instances_provider.dart';
import 'package:olivos_companion/state/local_instances_provider.dart';
import 'package:path/path.dart' as p;

import 'support/memory_instance_store.dart';

class _RecordingLocalInstanceService extends LocalInstanceService {
  final startedProfiles = <InstanceProfile>[];

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream =>
      const Stream<Map<String, LocalInstanceState>>.empty();

  @override
  LocalInstanceState stateOf(String instanceId) => LocalInstanceState.stopped;

  @override
  Future<void> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    startedProfiles.add(profile);
  }

  @override
  Future<void> dispose() async {}
}

InstanceProfile _localProfile(String id, String name, int port, String dir) {
  return InstanceProfile(
    id: id,
    name: name,
    baseUrl: 'http://127.0.0.1:$port',
    kind: InstanceKind.local,
    local: LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '/src',
      instanceDir: dir,
      port: port,
    ),
  );
}

Future<void> _writeInstanceConfig(
  String instanceDir,
  int port, {
  String host = '127.0.0.1',
}) async {
  final file = File(p.join(instanceDir, 'data', 'conf', 'config.json'));
  await file.parent.create(recursive: true);
  await file.writeAsString(
    jsonEncode(<String, dynamic>{
      'models': <String, dynamic>{
        'OlivOS_webUI': <String, dynamic>{
          'server': <String, dynamic>{'host': host, 'port': port},
        },
      },
    }),
  );
}

ProviderContainer _container(
  MemoryInstanceStore store,
  LocalInstanceService service,
) {
  final container = ProviderContainer(
    overrides: [
      instanceStoreProvider.overrideWithValue(store),
      localInstanceServiceProvider.overrideWithValue(service),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('olivos-port-sync-');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('启动前读取 config.json 端口并同步实例地址', () async {
    final port = await findAvailableLocalPort(startPort: 31000);
    final dir = p.join(temp.path, 'instances', 'a');
    await _writeInstanceConfig(dir, port);
    final profile = _localProfile('a', 'A', 20480, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profile);

    expect(effective.local!.port, port);
    expect(effective.baseUrl, 'http://127.0.0.1:$port');
    expect(service.startedProfiles.single.local!.port, port);
    expect(service.startedProfiles.single.baseUrl, 'http://127.0.0.1:$port');
    final saved = store.profiles.single;
    expect(saved.local!.port, port);
    expect(saved.baseUrl, 'http://127.0.0.1:$port');
    final config = await const LocalWebUiConfigStore().read(
      LocalInstancePaths(profile.local!),
    );
    expect(config.port, port);
  });

  test('启动前 config.json 端口被占用时修正并写回 config.json', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(occupied.close);
    final occupiedPort = occupied.port;
    final dir = p.join(temp.path, 'instances', 'a');
    await _writeInstanceConfig(dir, occupiedPort);
    final profile = _localProfile('a', 'A', occupiedPort, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profile);

    final newPort = effective.local!.port;
    expect(newPort, isNot(occupiedPort));
    expect(effective.baseUrl, 'http://127.0.0.1:$newPort');
    expect(service.startedProfiles.single.local!.port, newPort);
    final saved = store.profiles.single;
    expect(saved.local!.port, newPort);
    expect(saved.baseUrl, 'http://127.0.0.1:$newPort');
    final config = await const LocalWebUiConfigStore().read(
      LocalInstancePaths(profile.local!),
    );
    expect(config.port, newPort);
    expect(config.host, '127.0.0.1');
  });

  test('启动前保留空闲且一致的 config.json 端口，不修改配置文件', () async {
    final port = await findAvailableLocalPort(startPort: 32000);
    final dir = p.join(temp.path, 'instances', 'a');
    await _writeInstanceConfig(dir, port);
    final configFile = File(
      LocalInstancePaths(_localProfile('a', 'A', port, dir).local!)
          .patchConfPath,
    );
    final before = await configFile.readAsString();
    final profile = _localProfile('a', 'A', port, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profile);

    expect(effective.local!.port, port);
    expect(effective.baseUrl, 'http://127.0.0.1:$port');
    expect(await configFile.readAsString(), before);
    expect(store.saveCount, 0);
    expect(service.startedProfiles.single.local!.port, port);
  });

  test('config.json 中的自定义监听地址在同步端口时保留', () async {
    final port = await findAvailableLocalPort(startPort: 33000);
    final dir = p.join(temp.path, 'instances', 'a');
    await _writeInstanceConfig(dir, port, host: '0.0.0.0');
    final profile = _localProfile('a', 'A', 20480, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profile);

    expect(effective.local!.port, port);
    expect(effective.baseUrl, 'http://127.0.0.1:$port');
    final config = await const LocalWebUiConfigStore().read(
      LocalInstancePaths(profile.local!),
    );
    expect(config.host, '0.0.0.0');
    expect(config.port, port);
  });
}
