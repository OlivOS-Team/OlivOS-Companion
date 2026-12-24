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
  final startedProfiles = <InstanceProfile>[];
  int claimCalls = 0;
  InstanceProfile Function(InstanceProfile profile)? resultBuilder;

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream =>
      const Stream<Map<String, LocalInstanceState>>.empty();

  @override
  LocalInstanceState stateOf(String instanceId) => LocalInstanceState.stopped;

  @override
  Future<bool> claimAutoStart() {
    claimCalls++;
    return super.claimAutoStart();
  }

  @override
  Future<InstanceProfile> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    startedProfiles.add(profile);
    return resultBuilder?.call(profile) ?? profile;
  }

  @override
  Future<void> dispose() async {}
}

InstanceProfile _localProfile(
  String id,
  String name,
  int port, {
  bool autoStart = false,
}) {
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
      autoStart: autoStart,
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

Future<void> _waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('start 使用服务端对齐后的 profile 并写回实例列表', () async {
    final profile = _localProfile('a', 'A', 20480);
    final aligned = profile.copyWith(
      baseUrl: 'http://127.0.0.1:31000',
      local: profile.local!.copyWith(port: 31000),
    );
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final service = _RecordingLocalInstanceService()
      ..resultBuilder = (_) => aligned;
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    final effective = await container
        .read(localInstanceStatesProvider.notifier)
        .start(profile: profile);

    expect(effective.local!.port, 31000);
    expect(effective.baseUrl, 'http://127.0.0.1:31000');
    expect(service.startedProfiles.single.local!.port, 20480);
    final saved = store.profiles.single;
    expect(saved.local!.port, 31000);
    expect(saved.baseUrl, 'http://127.0.0.1:31000');
  });

  test('启动软件后按页面顺序依次提交自动启动实例且只触发一次', () async {
    final a = _localProfile('a', 'A', 20480, autoStart: true);
    final b = _localProfile('b', 'B', 20481);
    final c = _localProfile('c', 'C', 20482, autoStart: true);
    final remote = InstanceProfile(
      id: 'remote',
      name: 'Remote',
      baseUrl: 'http://192.168.1.10:20480',
    );
    final store = MemoryInstanceStore(
      initialProfiles: [a, b, remote, c],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b', 'c': 'pw-c'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);

    container.read(localInstanceStatesProvider);
    await _waitFor(() => service.startedProfiles.length == 2);

    expect(service.startedProfiles.map((profile) => profile.id).toList(), [
      'a',
      'c',
    ]);
    expect(service.claimCalls, 1);

    // A second window connected to the same service must not auto start again.
    final second = _container(store, service);
    second.read(localInstanceStatesProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(service.claimCalls, 2);
    expect(service.startedProfiles, hasLength(2));
  });

  test('本地实例自动启动开关保存在实例列表中', () async {
    final a = _localProfile('a', 'A', 20480);
    final b = _localProfile('b', 'B', 20481);
    final store = MemoryInstanceStore(
      initialProfiles: [a, b],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final service = _RecordingLocalInstanceService();
    final container = _container(store, service);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .setLocalAutoStart(id: 'b', autoStart: true);

    expect(store.profiles.map((profile) => profile.id).toList(), ['a', 'b']);
    expect(store.profiles[0].local!.autoStart, isFalse);
    expect(store.profiles[1].local!.autoStart, isTrue);

    await container
        .read(instancesProvider.notifier)
        .setLocalAutoStart(id: 'b', autoStart: false);
    expect(store.profiles[1].local!.autoStart, isFalse);
  });
}
