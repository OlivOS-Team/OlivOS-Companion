import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/local_runtime.dart';
import 'package:olivos_companion/data/local_webui_config.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

import 'support/memory_instance_store.dart';

class _FakeRuntime implements LocalInstanceRuntimeContract {
  final _controller =
      StreamController<Map<String, LocalInstanceState>>.broadcast();
  final states = <String, LocalInstanceState>{};
  final starts = <InstanceProfile>[];
  final stops = <String>[];
  Completer<void>? startGate;
  int activeStarts = 0;
  int maxConcurrentStarts = 0;

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream => _controller.stream;

  @override
  LocalInstanceState stateOf(String instanceId) =>
      states[instanceId] ?? LocalInstanceState.stopped;

  void _setState(String instanceId, LocalInstanceState state) {
    states[instanceId] = state;
    if (!_controller.isClosed) {
      _controller.add(Map<String, LocalInstanceState>.unmodifiable(states));
    }
  }

  @override
  void markPreparing(String instanceId) {
    _setState(
      instanceId,
      const LocalInstanceState(status: LocalInstanceStateStatus.preparing),
    );
  }

  @override
  void markWaiting(String instanceId) {
    _setState(
      instanceId,
      const LocalInstanceState(status: LocalInstanceStateStatus.waiting),
    );
  }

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
    starts.add(profile);
    activeStarts++;
    if (activeStarts > maxConcurrentStarts) {
      maxConcurrentStarts = activeStarts;
    }
    _setState(
      profile.id,
      const LocalInstanceState(status: LocalInstanceStateStatus.starting),
    );
    final gate = startGate;
    startGate = null;
    if (gate != null) {
      await gate.future;
    }
    activeStarts--;
    _setState(
      profile.id,
      const LocalInstanceState(status: LocalInstanceStateStatus.running),
    );
  }

  @override
  Future<void> resetWebUiPassword({
    required InstanceProfile profile,
    required String password,
  }) async {}

  @override
  Future<void> restoreRunningInstance() async {}

  @override
  Future<void> stop(String instanceId) async {
    stops.add(instanceId);
    _setState(instanceId, LocalInstanceState.stopped);
  }

  @override
  Future<void> stopAll() async {
    for (final id in states.keys.toList()) {
      _setState(id, LocalInstanceState.stopped);
    }
  }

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
    final pythonFile = File(paths.pythonExecutable(isWindows: false));
    await pythonFile.parent.create(recursive: true);
    await pythonFile.writeAsString('');
    return pythonFile.path;
  }
}

InstanceProfile _profile(String id, int port, String dir) {
  return InstanceProfile(
    id: id,
    name: id,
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

LocalInstanceService _service(
  Directory temp,
  MemoryInstanceStore store,
  _FakeRuntime runtime,
) {
  return LocalInstanceService(
    settingsStore: SettingsStore(dataDirectory: temp),
    instanceStore: store,
    runtimeManager: _RecordingRuntimeManager(),
    instanceRuntime: runtime,
    directoriesResolver: (_) async => LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    ),
    isWindows: false,
  );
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
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('olivos-start-queue-');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('启动前读取 config.json 端口并同步实例地址', () async {
    final port = await findAvailableLocalPort(startPort: 31000);
    final dir = p.join(temp.path, 'instances', 'a');
    await _writeInstanceConfig(dir, port);
    final profile = _profile('a', 20480, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = _service(temp, store, runtime);

    final effective = await service.startInstance(
      profile: profile,
      password: 'pw-a',
    );

    expect(effective.local!.port, port);
    expect(effective.baseUrl, 'http://127.0.0.1:$port');
    expect(runtime.starts.single.local!.port, port);
    expect(runtime.starts.single.baseUrl, 'http://127.0.0.1:$port');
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
    final profile = _profile('a', occupiedPort, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = _service(temp, store, runtime);

    final effective = await service.startInstance(
      profile: profile,
      password: 'pw-a',
    );

    final newPort = effective.local!.port;
    expect(newPort, isNot(occupiedPort));
    expect(effective.baseUrl, 'http://127.0.0.1:$newPort');
    expect(runtime.starts.single.local!.port, newPort);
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
      LocalInstancePaths(_profile('a', port, dir).local!).patchConfPath,
    );
    final before = await configFile.readAsString();
    final profile = _profile('a', port, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = _service(temp, store, runtime);

    final effective = await service.startInstance(
      profile: profile,
      password: 'pw-a',
    );

    expect(effective.local!.port, port);
    expect(effective.baseUrl, 'http://127.0.0.1:$port');
    expect(await configFile.readAsString(), before);
    expect(store.saveCount, 0);
    expect(runtime.starts.single.local!.port, port);
  });

  test('config.json 中的自定义监听地址在同步端口时保留', () async {
    final port = await findAvailableLocalPort(startPort: 33000);
    final dir = p.join(temp.path, 'instances', 'a');
    await _writeInstanceConfig(dir, port, host: '0.0.0.0');
    final profile = _profile('a', 20480, dir);
    final store = MemoryInstanceStore(
      initialProfiles: [profile],
      initialPasswords: const {'a': 'pw-a'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = _service(temp, store, runtime);

    final effective = await service.startInstance(
      profile: profile,
      password: 'pw-a',
    );

    expect(effective.local!.port, port);
    expect(effective.baseUrl, 'http://127.0.0.1:$port');
    final config = await const LocalWebUiConfigStore().read(
      LocalInstancePaths(profile.local!),
    );
    expect(config.host, '0.0.0.0');
    expect(config.port, port);
  });

  test('启动中的实例让后续启动进入等待中并按队列依次启动', () async {
    final portA = await findAvailableLocalPort(startPort: 34000);
    final portB = await findAvailableLocalPort(startPort: 35000);
    final dirA = p.join(temp.path, 'instances', 'a');
    final dirB = p.join(temp.path, 'instances', 'b');
    await _writeInstanceConfig(dirA, portA);
    await _writeInstanceConfig(dirB, portB);
    final profileA = _profile('a', portA, dirA);
    final profileB = _profile('b', portB, dirB);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final gate = Completer<void>();
    runtime.startGate = gate;
    final service = _service(temp, store, runtime);

    final startA = service.startInstance(profile: profileA, password: 'pw-a');
    await _waitFor(() => runtime.starts.length == 1);
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.starting);

    final startB = service.startInstance(profile: profileB, password: 'pw-b');
    expect(runtime.stateOf('b').status, LocalInstanceStateStatus.waiting);
    expect(runtime.stateOf('b').isTransitioning, isTrue);
    expect(runtime.starts, hasLength(1));

    gate.complete();
    await startA;
    await startB;

    expect(runtime.starts.map((profile) => profile.id).toList(), ['a', 'b']);
    expect(runtime.maxConcurrentStarts, 1);
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.running);
    expect(runtime.stateOf('b').status, LocalInstanceStateStatus.running);
  });

  test('停止等待中的实例会立即取消排队而不等待前一个实例', () async {
    final portA = await findAvailableLocalPort(startPort: 36000);
    final portB = await findAvailableLocalPort(startPort: 37000);
    final dirA = p.join(temp.path, 'instances', 'a');
    final dirB = p.join(temp.path, 'instances', 'b');
    await _writeInstanceConfig(dirA, portA);
    await _writeInstanceConfig(dirB, portB);
    final profileA = _profile('a', portA, dirA);
    final profileB = _profile('b', portB, dirB);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final gate = Completer<void>();
    runtime.startGate = gate;
    final service = _service(temp, store, runtime);

    final startA = service.startInstance(profile: profileA, password: 'pw-a');
    await _waitFor(() => runtime.starts.length == 1);
    final startB = service.startInstance(profile: profileB, password: 'pw-b');
    final expectation = expectLater(
      startB,
      throwsA(isA<LocalInstanceCancelledException>()),
    );
    expect(runtime.stateOf('b').status, LocalInstanceStateStatus.waiting);

    await service.stopInstance('b').timeout(const Duration(seconds: 2));
    await expectation;
    expect(runtime.stateOf('b').status, LocalInstanceStateStatus.stopped);

    gate.complete();
    await startA;
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.running);
    expect(runtime.starts.map((profile) => profile.id).toList(), ['a']);
  });

  test('同端口时启动实例保留自己的端口并挪走已停止实例', () async {
    final sharedPort = await findAvailableLocalPort(startPort: 38000);
    final dirA = p.join(temp.path, 'instances', 'a');
    final dirB = p.join(temp.path, 'instances', 'b');
    await _writeInstanceConfig(dirA, sharedPort);
    await _writeInstanceConfig(dirB, sharedPort);
    final profileA = _profile('a', sharedPort, dirA);
    final profileB = _profile('b', sharedPort, dirB);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = _service(temp, store, runtime);

    final startedA = await service.startInstance(
      profile: profileA,
      password: 'pw-a',
    );
    expect(startedA.local!.port, sharedPort);
    expect(runtime.starts.single.local!.port, sharedPort);

    final savedB = store.profiles.firstWhere((profile) => profile.id == 'b');
    expect(savedB.local!.port, isNot(sharedPort));
    expect(savedB.baseUrl, 'http://127.0.0.1:${savedB.local!.port}');
    final configB = await const LocalWebUiConfigStore().read(
      LocalInstancePaths(profileB.local!),
    );
    expect(configB.port, savedB.local!.port);

    final startedB = await service.startInstance(
      profile: profileB,
      password: 'pw-b',
    );
    expect(startedB.local!.port, savedB.local!.port);
    expect(runtime.starts.map((profile) => profile.id).toList(), ['a', 'b']);
    expect(runtime.starts[1].local!.port, savedB.local!.port);
    expect(runtime.starts[1].local!.port, isNot(sharedPort));
  });

  test('启动中实例占用的端口不会分给同一端口的另一个实例', () async {
    final sharedPort = await findAvailableLocalPort(startPort: 39000);
    final dirA = p.join(temp.path, 'instances', 'a');
    final dirB = p.join(temp.path, 'instances', 'b');
    await _writeInstanceConfig(dirA, sharedPort);
    await _writeInstanceConfig(dirB, sharedPort);
    final profileA = _profile('a', sharedPort, dirA);
    final profileB = _profile('b', sharedPort, dirB);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = _service(temp, store, runtime);
    final gate = Completer<void>();
    runtime.startGate = gate;

    final startA = service.startInstance(profile: profileA, password: 'pw-a');
    await _waitFor(() => runtime.starts.length == 1);
    // A is starting on sharedPort and has already moved the stopped B away.
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.starting);

    final startB = service.startInstance(profile: profileB, password: 'pw-b');
    expect(runtime.stateOf('b').status, LocalInstanceStateStatus.waiting);
    gate.complete();
    await startA;
    final startedB = await startB;

    expect(runtime.starts.map((profile) => profile.id).toList(), ['a', 'b']);
    expect(runtime.starts[0].local!.port, sharedPort);
    expect(startedB.local!.port, isNot(sharedPort));
    expect(runtime.starts[1].local!.port, isNot(sharedPort));
  });

  test('端口被其他运行中本地实例占用时自动改端口并保存', () async {
    final sharedPort = await findAvailableLocalPort(startPort: 40000);
    final dirA = p.join(temp.path, 'instances', 'a');
    final dirB = p.join(temp.path, 'instances', 'b');
    await _writeInstanceConfig(dirA, sharedPort);
    await _writeInstanceConfig(dirB, sharedPort);
    final profileA = _profile('a', sharedPort, dirA);
    final profileB = _profile('b', sharedPort, dirB);
    final store = MemoryInstanceStore(
      initialProfiles: [profileA, profileB],
      initialPasswords: const {'a': 'pw-a', 'b': 'pw-b'},
    );
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    runtime.states['a'] = const LocalInstanceState(
      status: LocalInstanceStateStatus.running,
    );
    final service = _service(temp, store, runtime);

    final startedB = await service.startInstance(
      profile: profileB,
      password: 'pw-b',
    );

    expect(startedB.local!.port, isNot(sharedPort));
    expect(startedB.baseUrl, 'http://127.0.0.1:${startedB.local!.port}');
    final savedA = store.profiles.firstWhere((profile) => profile.id == 'a');
    expect(savedA.local!.port, sharedPort);
    final savedB = store.profiles.firstWhere((profile) => profile.id == 'b');
    expect(savedB.local!.port, startedB.local!.port);
    final configB = await const LocalWebUiConfigStore().read(
      LocalInstancePaths(profileB.local!),
    );
    expect(configB.port, startedB.local!.port);
  });

  test('claimAutoStart 每次服务生命周期只成功一次', () async {
    final runtime = _FakeRuntime();
    addTearDown(runtime.dispose);
    final service = _service(temp, MemoryInstanceStore(), runtime);
    expect(await service.claimAutoStart(), isTrue);
    expect(await service.claimAutoStart(), isFalse);
  });
}
