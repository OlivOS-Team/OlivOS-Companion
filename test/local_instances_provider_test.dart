import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/state/instances_provider.dart';
import 'package:olivos_companion/state/local_instances_provider.dart';

import 'support/memory_instance_store.dart';

class _RecordingLocalInstanceService extends LocalInstanceService {
  _RecordingLocalInstanceService({this.states = const {}});

  final Map<String, LocalInstanceState> states;
  final startedProfiles = <InstanceProfile>[];

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream =>
      const Stream<Map<String, LocalInstanceState>>.empty();

  @override
  LocalInstanceState stateOf(String instanceId) =>
      states[instanceId] ?? LocalInstanceState.stopped;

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

InstanceProfile _localProfile(String id, String name, int port) {
  return InstanceProfile(
    id: id,
    name: name,
    baseUrl: 'http://127.0.0.1:$port',
    kind: InstanceKind.local,
    local: LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '/src',
      instanceDir: '/inst/$id',
      port: port,
    ),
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
  test('启动时保留自己的端口并给同端口的已停止实例改端口', () async {
    final sharedPort = await findAvailableLocalPort(startPort: 31000);
    final profileA = _localProfile('a', 'A', sharedPort);
    final profileB = _localProfile('b', 'B', sharedPort);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profileB);

    expect(effective.local!.port, sharedPort);
    expect(effective.baseUrl, 'http://127.0.0.1:$sharedPort');
    expect(service.startedProfiles, hasLength(1));
    expect(service.startedProfiles.single.local!.port, sharedPort);
    expect(
      service.startedProfiles.single.baseUrl,
      'http://127.0.0.1:$sharedPort',
    );

    final savedB = store.profiles.firstWhere((profile) => profile.id == 'b');
    expect(savedB.local!.port, sharedPort);
    expect(savedB.baseUrl, 'http://127.0.0.1:$sharedPort');
    final savedA = store.profiles.firstWhere((profile) => profile.id == 'a');
    expect(savedA.local!.port, isNot(sharedPort));
    expect(savedA.baseUrl, 'http://127.0.0.1:${savedA.local!.port}');
  });

  test('启动时若其他本地实例正在占用该端口则自动改端口并保存', () async {
    final sharedPort = await findAvailableLocalPort(startPort: 31100);
    final profileA = _localProfile('a', 'A', sharedPort);
    final profileB = _localProfile('b', 'B', sharedPort);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final service = _RecordingLocalInstanceService(
      states: const {
        'a': LocalInstanceState(status: LocalInstanceStateStatus.running),
      },
    );
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profileB);

    final newPort = effective.local!.port;
    expect(newPort, isNot(sharedPort));
    expect(effective.baseUrl, 'http://127.0.0.1:$newPort');
    expect(service.startedProfiles, hasLength(1));
    expect(service.startedProfiles.single.local!.port, newPort);
    expect(service.startedProfiles.single.baseUrl, 'http://127.0.0.1:$newPort');

    final savedB = store.profiles.firstWhere((profile) => profile.id == 'b');
    expect(savedB.local!.port, newPort);
    expect(savedB.baseUrl, 'http://127.0.0.1:$newPort');
    final savedA = store.profiles.firstWhere((profile) => profile.id == 'a');
    expect(savedA.local!.port, sharedPort);
    expect(savedA.baseUrl, 'http://127.0.0.1:$sharedPort');
  });

  test('启动时空闲且不冲突的端口保持不变', () async {
    final portA = await findAvailableLocalPort(startPort: 32000);
    final portB = await findAvailableLocalPort(startPort: 33000);
    final profileA = _localProfile('a', 'A', portA);
    final profileB = _localProfile('b', 'B', portB);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profileB);

    expect(effective.local!.port, portB);
    expect(effective.baseUrl, 'http://127.0.0.1:$portB');
    expect(service.startedProfiles.single.local!.port, portB);
    expect(
      store.profiles.firstWhere((profile) => profile.id == 'b').local!.port,
      portB,
    );
    expect(
      store.profiles.firstWhere((profile) => profile.id == 'a').local!.port,
      portA,
    );
  });
}
