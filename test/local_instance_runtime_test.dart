import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/local_bootstrap.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

class _FakeProcess implements Process {
  _FakeProcess(this.pid);

  @override
  final int pid;

  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Future<int> get exitCode => _exit.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    completeExit(-1);
    return true;
  }

  void emitStdout(String text) => _stdout.add(text.codeUnits);
  void emitStderr(String text) => _stderr.add(text.codeUnits);

  void completeExit(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
    if (!_stdout.isClosed) _stdout.close();
    if (!_stderr.isClosed) _stderr.close();
  }
}

class _FakeHealthChecker implements InstanceHealthChecker {
  _FakeHealthChecker({this.ready = true});

  bool ready;
  int calls = 0;
  final List<String> urls = [];

  @override
  Future<bool> isReady({
    required String baseUrl,
    required Duration timeout,
  }) async {
    calls++;
    urls.add(baseUrl);
    return ready;
  }
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('olivos-runtime-inst-');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  LocalDirectories directories() {
    return LocalDirectories(
      root: temp,
      sources: Directory(p.join(temp.path, 'sources')),
      instances: Directory(p.join(temp.path, 'instances')),
      runtimes: Directory(p.join(temp.path, 'runtimes')),
      cache: Directory(p.join(temp.path, 'cache')),
    );
  }

  InstanceProfile profileFor({int port = 20480}) {
    final instanceDir = p.join(temp.path, 'instances', 'local-1');
    return InstanceProfile(
      id: 'local-1',
      name: '本地实例',
      baseUrl: 'http://127.0.0.1:$port',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: p.join(temp.path, 'sources', '1.0.8-beta.10'),
        instanceDir: instanceDir,
        port: port,
      ),
    );
  }

  LocalBootstrap successBootstrap() {
    return LocalBootstrap(
      executor: (_) async =>
          ProcessResult(1, 0, '${LocalBootstrap.successMarker}\n', ''),
    );
  }

  test('启动实例：传递参数/环境/cwd、等待就绪、写日志并停止', () async {
    final process = _FakeProcess(1234);
    final started = <String>[];
    final health = _FakeHealthChecker();
    var stopped = 0;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      readyTimeout: const Duration(seconds: 1),
      pollInterval: const Duration(milliseconds: 1),
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            started.add(executable);
            expect(
              workingDirectory,
              p.join(temp.path, 'instances', 'local-1', 'data'),
            );
            expect(arguments, containsAll(<String>['--booter', '--no-gui']));
            expect(
              arguments[1].endsWith(
                p.join('sources', '1.0.8-beta.10', 'main.py'),
              ),
              isTrue,
            );
            expect(
              environment?['UV_CACHE_DIR'],
              p.join(temp.path, 'cache', 'uv'),
            );
            return process;
          },
      healthChecker: health,
      processTreeStopper: (p, isWindows) async {
        stopped++;
        process.completeExit(-1);
      },
      bootstrap: successBootstrap(),
    );

    await runtime.start(
      profile: profileFor(),
      pythonExecutable: '/venv/bin/python',
      directories: directories(),
      network: const NetworkSettings(proxyMode: ProxyMode.direct),
      password: 'password123',
      language: 'zh-CN',
    );

    expect(started, ['/venv/bin/python']);
    expect(health.urls, ['http://127.0.0.1:20480']);
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.running);
    expect(runtime.stateOf('local-1').pid, 1234);

    process.emitStdout('hello from olivos\n');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final logFile = File(
      p.join(temp.path, 'instances', 'local-1', 'logs', 'instance.log'),
    );
    expect(logFile.existsSync(), isTrue);
    expect(logFile.readAsStringSync(), contains('hello from olivos'));

    await runtime.stop('local-1');
    expect(stopped, 1);
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.stopped);
    await runtime.dispose();
  });

  test('进程在就绪前退出时进入错误状态并抛出异常', () async {
    final process = _FakeProcess(321);
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      readyTimeout: const Duration(milliseconds: 200),
      pollInterval: const Duration(milliseconds: 5),
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            Future<void>.microtask(() => process.completeExit(2));
            return process;
          },
      healthChecker: _FakeHealthChecker(ready: false),
      bootstrap: successBootstrap(),
    );

    await expectLater(
      runtime.start(
        profile: profileFor(),
        pythonExecutable: '/venv/bin/python',
        directories: directories(),
        network: const NetworkSettings(proxyMode: ProxyMode.direct),
        password: 'password123',
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.error);
    expect(runtime.stateOf('local-1').error, contains('exited'));
    await runtime.dispose();
  });

  test('等待就绪超时会终止进程并报错', () async {
    final process = _FakeProcess(456);
    var stopped = 0;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      readyTimeout: const Duration(milliseconds: 60),
      pollInterval: const Duration(milliseconds: 10),
      processStarter: (
        executable,
        arguments, {
        workingDirectory,
        environment,
      }) async => process,
      healthChecker: _FakeHealthChecker(ready: false),
      processTreeStopper: (p, isWindows) async {
        stopped++;
        process.completeExit(-1);
      },
      bootstrap: successBootstrap(),
    );

    await expectLater(
      runtime.start(
        profile: profileFor(),
        pythonExecutable: '/venv/bin/python',
        directories: directories(),
        network: const NetworkSettings(proxyMode: ProxyMode.direct),
        password: 'password123',
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(stopped, 1);
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.error);
    await runtime.dispose();
  });

  test('运行中崩溃进入错误状态且不自动重启', () async {
    final process = _FakeProcess(789);
    var starts = 0;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      readyTimeout: const Duration(seconds: 1),
      pollInterval: const Duration(milliseconds: 1),
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            starts++;
            return process;
          },
      healthChecker: _FakeHealthChecker(),
      bootstrap: successBootstrap(),
    );

    await runtime.start(
      profile: profileFor(),
      pythonExecutable: '/venv/bin/python',
      directories: directories(),
      network: const NetworkSettings(proxyMode: ProxyMode.direct),
      password: 'password123',
    );

    final errorState = runtime.stateStream.firstWhere(
      (states) => states['local-1']?.status == LocalInstanceStateStatus.error,
    );
    process.completeExit(3);
    final states = await errorState.timeout(const Duration(seconds: 2));
    expect(states['local-1']?.error, contains('exit 3'));
    expect(starts, 1);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(starts, 1);
    await runtime.dispose();
  });

  test('引导失败时不启动进程并进入错误状态', () async {
    var started = 0;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            started++;
            return _FakeProcess(1);
          },
      healthChecker: _FakeHealthChecker(),
      bootstrap: LocalBootstrap(
        executor: (_) async => ProcessResult(1, 1, '', 'bad config'),
      ),
    );

    await expectLater(
      runtime.start(
        profile: profileFor(),
        pythonExecutable: '/venv/bin/python',
        directories: directories(),
        network: const NetworkSettings(proxyMode: ProxyMode.direct),
        password: 'password123',
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(started, 0);
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.error);
    await runtime.dispose();
  });
}
