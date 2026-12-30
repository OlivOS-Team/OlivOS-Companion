import 'dart:async';
import 'dart:io';

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/local_bootstrap.dart';
import 'package:olivos_companion/data/local_environment.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/local_webui_auth.dart';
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

  void emitStdout(String text) => _stdout.add(utf8.encode(text));
  void emitStderr(String text) => _stderr.add(utf8.encode(text));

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

class _BlockingBootstrap extends LocalBootstrap {
  _BlockingBootstrap(this.started);

  final Completer<void> started;

  @override
  Future<void> prepare({
    required LocalInstancePaths paths,
    required String pythonExecutable,
    required String sourceDir,
    required int port,
    Map<String, String>? environment,
    LocalOperationCancellation? cancellation,
  }) async {
    if (!started.isCompleted) started.complete();
    cancellation?.throwIfCancelled();
    await (cancellation?.whenCancelled ?? Completer<void>().future);
    cancellation?.throwIfCancelled();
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

  InstanceProfile profileFor({int port = 20480, String? baseUrl}) {
    final instanceDir = p.join(temp.path, 'instances', 'local-1');
    return InstanceProfile(
      id: 'local-1',
      name: '本地实例',
      baseUrl: baseUrl ?? 'http://127.0.0.1:$port',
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
    final profile = profileFor(baseUrl: 'http://192.168.3.4:20480');
    final paths = LocalInstancePaths(profile.local!);
    await Directory(paths.confDirectory).create(recursive: true);
    await File(paths.basicConfPath).writeAsString('{"custom":true}');
    await LocalWebUiAuth.ensureAuthFile(
      path: paths.authPath,
      password: 'old-password',
    );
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
            expect(arguments, isNot(contains('--lang')));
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
            expect(environment?.containsKey('OLIVOS_WEBUI_HOST'), isFalse);
            expect(environment?.containsKey('OLIVOS_WEBUI_PORT'), isFalse);
            expect(environment?.containsKey('OLIVOS_LANGUAGE'), isFalse);
            expect(
              File(paths.basicConfPath).readAsStringSync(),
              '{"custom":true}',
            );
            return process;
          },
      healthChecker: health,
      processTreeStopper: (p, isWindows) async {
        stopped++;
        process.completeExit(-1);
      },
      bootstrap: LocalBootstrap(
        executor: (_) async {
          final auth = jsonDecode(
            await File(paths.authPath).readAsString(),
          ) as Map<String, dynamic>;
          expect(LocalWebUiAuth.verifyPassword('password123', auth), isTrue);
          expect(LocalWebUiAuth.verifyPassword('old-password', auth), isFalse);
          return ProcessResult(1, 0, '${LocalBootstrap.successMarker}\n', '');
        },
      ),
    );

    await runtime.start(
      profile: profile,
      pythonExecutable: '/venv/bin/python',
      directories: directories(),
      network: const NetworkSettings(proxyMode: ProxyMode.direct),
      password: 'password123',
      language: 'zh-CN',
    );

    expect(started, ['/venv/bin/python']);
    expect(await File(paths.basicConfPath).readAsString(), '{"custom":true}');
    expect(
      LocalWebUiAuth.verifyPassword(
        'password123',
        jsonDecode(await File(paths.authPath).readAsString()),
      ),
      isTrue,
    );
    expect(health.urls, ['http://192.168.3.4:20480']);
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.running);
    expect(runtime.stateOf('local-1').pid, 1234);

    process.emitStdout('hello from olivos\n');
    process.emitStdout('事件处理出错 中文日志\n');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final logFile = File(
      p.join(temp.path, 'instances', 'local-1', 'logs', 'instance.log'),
    );
    expect(logFile.existsSync(), isTrue);
    expect(logFile.readAsStringSync(), contains('hello from olivos'));
    expect(logFile.readAsStringSync(), contains('事件处理出错 中文日志'));

    await runtime.stop('local-1');
    expect(stopped, 1);
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.stopped);
    await runtime.dispose();
  });

  test('重置 WebUI 密码统一由 Dart 写入，源码未部署环境也可重置', () async {
    final sourceProfile = profileFor();
    final sourcePaths = LocalInstancePaths(sourceProfile.local!);
    await LocalWebUiAuth.ensureAuthFile(
      path: sourcePaths.authPath,
      password: 'old-password',
    );
    final runtime = LocalInstanceRuntime(isWindows: false);

    await runtime.resetWebUiPassword(
      profile: sourceProfile,
      password: 'new-password-123',
    );
    final updatedSource = jsonDecode(
      await File(sourcePaths.authPath).readAsString(),
    ) as Map<String, dynamic>;
    expect(
      LocalWebUiAuth.verifyPassword('new-password-123', updatedSource),
      isTrue,
    );
    expect(
      LocalWebUiAuth.verifyPassword('old-password', updatedSource),
      isFalse,
    );

    final releaseDir = p.join(temp.path, 'instances', 'release-reset');
    final releaseConfig = LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '',
      instanceDir: releaseDir,
      port: 20481,
      runtimeMode: LocalRuntimeMode.release,
      executablePath: p.join(releaseDir, 'runtime', 'OlivOS'),
    );
    final releaseProfile = InstanceProfile(
      id: 'release-reset',
      name: '发布成品实例',
      baseUrl: 'http://127.0.0.1:20481',
      kind: InstanceKind.local,
      local: releaseConfig,
    );
    final releasePaths = LocalInstancePaths(releaseConfig);
    await LocalWebUiAuth.ensureAuthFile(
      path: releasePaths.authPath,
      password: 'old-password',
    );
    await runtime.resetWebUiPassword(
      profile: releaseProfile,
      password: 'release-password-456',
    );
    final updatedRelease = jsonDecode(
      await File(releasePaths.authPath).readAsString(),
    ) as Map<String, dynamic>;
    expect(
      LocalWebUiAuth.verifyPassword('release-password-456', updatedRelease),
      isTrue,
    );
    expect(
      LocalWebUiAuth.verifyPassword('old-password', updatedRelease),
      isFalse,
    );

    await expectLater(
      runtime.resetWebUiPassword(profile: sourceProfile, password: ''),
      throwsA(isA<LocalInstanceException>()),
    );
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

  test('发布成品模式直接启动 CLI、准备配置认证并清理 _MEI 目录', () async {
    final instanceDir = p.join(temp.path, 'instances', 'release-1');
    final config = LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '',
      instanceDir: instanceDir,
      port: 20999,
      runtimeMode: LocalRuntimeMode.release,
      executablePath: p.join(instanceDir, 'runtime', 'OlivOS.exe'),
    );
    final paths = LocalInstancePaths(config);
    await Directory(paths.confDirectory).create(recursive: true);
    await File(paths.basicConfPath).writeAsString('{"custom":true}');
    final staleMei = Directory(p.join(paths.dataDirectory, '_MEIold'));
    await staleMei.create(recursive: true);
    await File(p.join(staleMei.path, 'stale.bin')).writeAsString('x');
    await Directory(p.dirname(config.executablePath!)).create(recursive: true);
    await File(config.executablePath!).writeAsString('fake-exe');
    final profile = InstanceProfile(
      id: 'release-1',
      name: '发布成品实例',
      baseUrl: 'http://127.0.0.1:20999',
      kind: InstanceKind.local,
      local: config,
    );
    final process = _FakeProcess(555);
    late String capturedExecutable;
    late List<String> capturedArguments;
    Map<String, String>? capturedEnvironment;
    var stopped = 0;
    var staleMeiSeenAtStart = true;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      readyTimeout: const Duration(seconds: 1),
      pollInterval: const Duration(milliseconds: 1),
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            capturedExecutable = executable;
            capturedArguments = arguments;
            capturedEnvironment = environment;
            staleMeiSeenAtStart = staleMei.existsSync();
            expect(
              File(paths.basicConfPath).readAsStringSync(),
              '{"custom":true}',
            );
            expect(workingDirectory, paths.dataDirectory);
            Directory(p.join(workingDirectory!, '_MEInew')).createSync();
            return process;
          },
      healthChecker: _FakeHealthChecker(),
      processTreeStopper: (p, isWindows) async {
        stopped++;
        process.completeExit(-1);
      },
      bootstrap: LocalBootstrap(
        executor: (_) async {
          throw StateError('bootstrap should not run for release builds');
        },
      ),
    );

    await runtime.start(
      profile: profile,
      pythonExecutable: '/should/not/be/used/python',
      directories: directories(),
      network: const NetworkSettings(proxyMode: ProxyMode.direct),
      password: 'test-password-123',
      language: 'zh-CN',
    );

    expect(capturedExecutable, config.executablePath);
    expect(capturedArguments, buildOlivOSReleaseStartArguments());
    expect(capturedEnvironment?.containsKey('OLIVOS_WEBUI_HOST'), isFalse);
    expect(capturedEnvironment?.containsKey('OLIVOS_WEBUI_PORT'), isFalse);
    expect(capturedEnvironment?.containsKey('OLIVOS_LANGUAGE'), isFalse);
    expect(staleMeiSeenAtStart, isFalse);
    expect(await File(paths.basicConfPath).readAsString(), '{"custom":true}');
    expect(File(paths.bootstrapScriptPath).existsSync(), isFalse);
    final patchConfig = jsonDecode(
      await File(paths.patchConfPath).readAsString(),
    ) as Map<String, dynamic>;
    expect(patchConfig['models']['OlivOS_update_check']['enable'], isFalse);
    expect(
      LocalWebUiAuth.verifyPassword(
        'test-password-123',
        jsonDecode(await File(paths.authPath).readAsString()),
      ),
      isTrue,
    );
    expect(
      runtime.stateOf('release-1').status,
      LocalInstanceStateStatus.running,
    );

    await runtime.stop('release-1');
    expect(stopped, 1);
    expect(
      runtime.stateOf('release-1').status,
      LocalInstanceStateStatus.stopped,
    );
    expect(
      Directory(p.join(paths.dataDirectory, '_MEInew')).existsSync(),
      isFalse,
    );
    await runtime.dispose();
  });

  test('发布成品可执行文件缺失时不启动进程并进入错误状态', () async {
    final instanceDir = p.join(temp.path, 'instances', 'release-missing');
    final config = LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '',
      instanceDir: instanceDir,
      port: 20480,
      runtimeMode: LocalRuntimeMode.release,
      executablePath: p.join(instanceDir, 'runtime', 'OlivOS.exe'),
    );
    final profile = InstanceProfile(
      id: 'release-missing',
      name: '发布成品实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: config,
    );
    var starts = 0;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            starts++;
            return _FakeProcess(1);
          },
      healthChecker: _FakeHealthChecker(),
    );

    await expectLater(
      runtime.start(
        profile: profile,
        pythonExecutable: '',
        directories: directories(),
        network: const NetworkSettings(proxyMode: ProxyMode.direct),
        password: 'test-password-123',
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(starts, 0);
    expect(
      runtime.stateOf('release-missing').status,
      LocalInstanceStateStatus.error,
    );
    expect(
      runtime.stateOf('release-missing').error,
      contains('Release executable is missing'),
    );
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

  test('准备阶段停止会中断启动并回到 stopped，不启动进程', () async {
    final bootstrapStarted = Completer<void>();
    var spawned = false;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      bootstrap: _BlockingBootstrap(bootstrapStarted),
      pollInterval: const Duration(milliseconds: 1),
      readyTimeout: const Duration(seconds: 1),
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            spawned = true;
            return _FakeProcess(1001);
          },
      processTreeStopper: (process, isWindows) async {
        process.kill();
      },
    );
    final startFuture = runtime.start(
      profile: profileFor(),
      pythonExecutable: '/fake/python',
      directories: directories(),
      password: 'secret',
    );
    final expectation = expectLater(
      startFuture,
      throwsA(isA<LocalInstanceCancelledException>()),
    );
    await bootstrapStarted.future;
    expect(
      runtime.stateOf('local-1').status,
      LocalInstanceStateStatus.preparing,
    );
    await runtime.stop('local-1');
    await expectation;
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.stopped);
    expect(spawned, isFalse);
    await runtime.dispose();
  });

  test('启动等待就绪期间停止会终止进程并回到 stopped', () async {
    final process = _FakeProcess(1002);
    final spawned = Completer<void>();
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      bootstrap: successBootstrap(),
      healthChecker: _FakeHealthChecker(ready: false),
      pollInterval: const Duration(milliseconds: 5),
      readyTimeout: const Duration(seconds: 5),
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            spawned.complete();
            return process;
          },
      processTreeStopper: (process, isWindows) async {
        process.kill();
      },
    );
    final startFuture = runtime.start(
      profile: profileFor(),
      pythonExecutable: '/fake/python',
      directories: directories(),
      password: 'secret',
    );
    final expectation = expectLater(
      startFuture,
      throwsA(isA<LocalInstanceCancelledException>()),
    );
    await spawned.future;
    await runtime.stop('local-1');
    await expectation;
    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.stopped);
    expect(process._exit.isCompleted, isTrue);
    await runtime.dispose();
  });

  test('markWaiting 将实例标记为等待中并纳入过渡状态', () async {
    final runtime = LocalInstanceRuntime(isWindows: false);
    addTearDown(runtime.dispose);

    runtime.markWaiting('local-1');

    expect(runtime.stateOf('local-1').status, LocalInstanceStateStatus.waiting);
    expect(runtime.stateOf('local-1').isTransitioning, isTrue);
  });

  test('PyPy 实例启动与准备配置时注入垫片环境覆盖', () async {
    final process = _FakeProcess(4321);
    final health = _FakeHealthChecker();
    final profile = InstanceProfile(
      id: 'local-1',
      name: '本地实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: p.join(temp.path, 'sources', '1.0.8'),
        instanceDir: p.join(temp.path, 'instances', 'local-1'),
        port: 20480,
        python: 'pypy:7.3.23',
      ),
    );
    final paths = LocalInstancePaths(profile.local!);
    await Directory(paths.confDirectory).create(recursive: true);
    await LocalWebUiAuth.ensureAuthFile(
      path: paths.authPath,
      password: 'password123',
    );
    Map<String, String>? startedEnvironment;
    Map<String, String>? bootstrapEnvironment;
    final runtime = LocalInstanceRuntime(
      isWindows: false,
      readyTimeout: const Duration(seconds: 1),
      pollInterval: const Duration(milliseconds: 1),
      processStarter:
          (executable, arguments, {workingDirectory, environment}) async {
            startedEnvironment = environment;
            return process;
          },
      healthChecker: health,
      processTreeStopper: (p, isWindows) async {
        process.completeExit(-1);
      },
      bootstrap: LocalBootstrap(
        executor: (command) async {
          bootstrapEnvironment = command.environment;
          return ProcessResult(1, 0, '${LocalBootstrap.successMarker}\n', '');
        },
      ),
      pypyEnvironmentOverridesBuilder: (config, paths, directories) async {
        expect(config.python, 'pypy:7.3.23');
        return const <String, String>{
          'PYTHONPATH': '/compat/pypy',
          'PYYAML_FORCE_LIBYAML': '0',
        };
      },
    );

    await runtime.start(
      profile: profile,
      pythonExecutable: '/venv/bin/python',
      directories: directories(),
      network: const NetworkSettings(proxyMode: ProxyMode.direct),
      password: 'password123',
    );

    expect(startedEnvironment?['PYTHONPATH'], '/compat/pypy');
    expect(startedEnvironment?['PYYAML_FORCE_LIBYAML'], '0');
    expect(bootstrapEnvironment?['PYTHONPATH'], '/compat/pypy');
    expect(bootstrapEnvironment?['PYYAML_FORCE_LIBYAML'], '0');
    await runtime.stop('local-1');
    await runtime.dispose();
  });
}
