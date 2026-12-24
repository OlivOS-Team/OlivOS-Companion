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
  InstanceProfile Function(InstanceProfile profile)? resultBuilder;

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream =>
      const Stream<Map<String, LocalInstanceState>>.empty();

  @override
  LocalInstanceState stateOf(String instanceId) => LocalInstanceState.stopped;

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
}
