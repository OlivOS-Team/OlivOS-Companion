import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/core/platform_capabilities.dart';
import 'package:olivos_companion/data/android_local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/local_webui_auth.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;

const _channel = MethodChannel('olivos_companion/local_runtime');

class _FakeHealthChecker implements InstanceHealthChecker {
  _FakeHealthChecker({this.ready = true});

  bool ready;
  int calls = 0;

  @override
  Future<bool> isReady({
    required String baseUrl,
    required Duration timeout,
  }) async {
    calls++;
    return ready;
  }
}

LocalDirectories _directories() {
  final root = Directory('/tmp/olivos-test');
  return LocalDirectories(
    root: root,
    sources: Directory('${root.path}/sources'),
    instances: Directory('${root.path}/instances'),
    runtimes: Directory('${root.path}/runtimes'),
    cache: Directory('${root.path}/cache'),
  );
}

Directory? _instanceRoot;
bool _authValidBeforeStart = false;

InstanceProfile _profile(String id, {int port = 20480}) {
  return InstanceProfile(
    id: id,
    name: id,
    baseUrl: 'http://127.0.0.1:$port',
    kind: InstanceKind.local,
    local: LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '/src',
      instanceDir: p.join(_instanceRoot!.path, 'instances', id),
      port: port,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;

  setUp(() async {
    _instanceRoot = await Directory.systemTemp.createTemp(
      'olivos-android-runtime-',
    );
    _authValidBeforeStart = false;
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          if (call.method == 'startInstance') {
            final args = Map<String, dynamic>.from(call.arguments as Map);
            final instanceDir = args['instanceDir'] as String;
            final authFile = File(
              LocalInstancePaths(
                LocalInstanceConfig(
                  tag: '1.0.8-beta.10',
                  sourceDir: args['sourceDir'] as String,
                  instanceDir: instanceDir,
                  port: args['port'] as int,
                ),
              ).authPath,
            );
            if (authFile.existsSync()) {
              try {
                final decoded = jsonDecode(authFile.readAsStringSync());
                _authValidBeforeStart = LocalWebUiAuth.verifyPassword(
                  args['password'] as String,
                  decoded,
                );
              } catch (_) {
                _authValidBeforeStart = false;
              }
            }
          }
          return true;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    if (_instanceRoot != null) {
      await _instanceRoot!.delete(recursive: true);
      _instanceRoot = null;
    }
  });

  test('启动通过 MethodChannel 调用服务，就绪后进入 running，停止后回到 stopped', () async {
    final health = _FakeHealthChecker();
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: health,
      pollInterval: const Duration(milliseconds: 1),
    );
    final profile = _profile('a');

    await runtime.start(
      profile: profile,
      pythonExecutable: '',
      directories: _directories(),
      password: 'secret',
      language: 'zh-CN',
    );

    expect(runtime.stateOf('a').isRunning, isTrue);
    expect(calls.single.method, 'startInstance');
    final args = Map<String, dynamic>.from(calls.single.arguments as Map);
    expect(args['instanceId'], 'a');
    expect(args['sourceDir'], '/src');
    expect(args['instanceDir'], profile.local!.instanceDir);
    expect(args['port'], 20480);
    expect(args['password'], 'secret');
    expect(args['language'], 'zh-CN');
    expect(_authValidBeforeStart, isTrue);
    final auth = jsonDecode(
      await File(LocalInstancePaths(profile.local!).authPath).readAsString(),
    );
    expect(LocalWebUiAuth.verifyPassword('secret', auth), isTrue);

    await runtime.stop('a');
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.stopped);
    expect(calls.last.method, 'stopInstance');
    expect(Map<String, dynamic>.from(calls.last.arguments as Map), {
      'instanceId': 'a',
    });
    await runtime.dispose();
  });

  test('Android 同一时间只允许运行一个本地实例', () async {
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
      pollInterval: const Duration(milliseconds: 1),
    );
    await runtime.start(
      profile: _profile('a'),
      pythonExecutable: '',
      directories: _directories(),
      password: 'secret',
    );
    await expectLater(
      runtime.start(
        profile: _profile('b', port: 20481),
        pythonExecutable: '',
        directories: _directories(),
        password: 'secret',
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    await runtime.stop('a');
    await runtime.dispose();
  });

  test('就绪超时会停止服务并进入错误状态', () async {
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(ready: false),
      readyTimeout: const Duration(milliseconds: 20),
      pollInterval: const Duration(milliseconds: 1),
    );
    await expectLater(
      runtime.start(
        profile: _profile('a'),
        pythonExecutable: '',
        directories: _directories(),
        password: 'secret',
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.error);
    expect(calls.map((call) => call.method), ['startInstance', 'stopInstance']);
    await runtime.dispose();
  });

  test('原生服务调用失败时进入错误状态', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          throw PlatformException(code: 'start_failed', message: 'boom');
        });
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
    );
    await expectLater(
      runtime.start(
        profile: _profile('a'),
        pythonExecutable: '',
        directories: _directories(),
        password: 'secret',
      ),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.error);
    await runtime.dispose();
  });

  test('Android 完整版拒绝发布成品运行方式', () async {
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
    );
    final profile = InstanceProfile(
      id: 'release',
      name: '发布成品',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: const LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '',
        instanceDir: '/inst/release',
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: '/inst/release/runtime/OlivOS',
      ),
    );

    await expectLater(
      runtime.start(
        profile: profile,
        pythonExecutable: '',
        directories: _directories(),
        password: 'secret',
      ),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('仅支持源码方式'),
        ),
      ),
    );
    expect(calls, isEmpty);
    await runtime.dispose();
  });

  test('包管理仅在非 Android 且非发布成品实例中可用', () {
    expect(
      localPackageManagementAvailable(isRelease: false, androidRuntime: true),
      isFalse,
    );
    expect(
      localPackageManagementAvailable(isRelease: true, androidRuntime: false),
      isFalse,
    );
    expect(
      localPackageManagementAvailable(isRelease: false, androidRuntime: false),
      isTrue,
    );
  });

  test('停止失败时抛出异常且保持运行态', () async {
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
      pollInterval: const Duration(milliseconds: 1),
    );
    await runtime.start(
      profile: _profile('a'),
      pythonExecutable: '',
      directories: _directories(),
      password: 'secret',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          if (call.method == 'stopInstance') {
            throw PlatformException(code: 'stop_timeout', message: 'busy');
          }
          return true;
        });
    await expectLater(
      runtime.stop('a'),
      throwsA(isA<LocalInstanceException>()),
    );
    expect(runtime.stateOf('a').isRunning, isTrue);
    await runtime.dispose();
  });

  test('restoreRunningInstance 恢复运行中状态，空结果不产生状态', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          if (call.method == 'getRunningInstance') {
            return <String, Object?>{'instanceId': 'a', 'port': 20480};
          }
          return true;
        });
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
    );
    await runtime.restoreRunningInstance();
    expect(runtime.stateOf('a').isRunning, isTrue);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          if (call.method == 'getRunningInstance') return null;
          return true;
        });
    final emptyRuntime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
    );
    await emptyRuntime.restoreRunningInstance();
    expect(emptyRuntime.stateOf('a').status, LocalInstanceStateStatus.stopped);
    await runtime.dispose();
    await emptyRuntime.dispose();
  });

  test('状态表为空时 stopAll 仍调用原生停止保证幂等', () async {
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
    );
    await runtime.stopAll();
    expect(calls.single.method, 'stopInstance');
    await runtime.dispose();
  });

  test('健康检查仅在应用前台时累计失败并自动停止', () async {
    final backgroundHealth = _FakeHealthChecker();
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: backgroundHealth,
      pollInterval: const Duration(milliseconds: 1),
      monitorInterval: const Duration(milliseconds: 10),
      isAppForeground: () => false,
    );
    await runtime.start(
      profile: _profile('a'),
      pythonExecutable: '',
      directories: _directories(),
      password: 'secret',
    );
    backgroundHealth.ready = false;
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(runtime.stateOf('a').isRunning, isTrue);
    expect(calls.where((call) => call.method == 'stopInstance'), isEmpty);
    await runtime.dispose();

    var foreground = false;
    final foregroundHealth = _FakeHealthChecker();
    final foregroundRuntime = AndroidLocalInstanceRuntime(
      healthChecker: foregroundHealth,
      pollInterval: const Duration(milliseconds: 1),
      monitorInterval: const Duration(milliseconds: 10),
      isAppForeground: () => foreground,
    );
    final startCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          startCalls.add(call);
          return true;
        });
    await foregroundRuntime.start(
      profile: _profile('b'),
      pythonExecutable: '',
      directories: _directories(),
      password: 'secret',
    );
    foregroundHealth.ready = false;
    foreground = true;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(
      foregroundRuntime.stateOf('b').status,
      LocalInstanceStateStatus.error,
    );
    expect(startCalls.any((call) => call.method == 'stopInstance'), isTrue);
    await foregroundRuntime.dispose();
  });

  test('启动等待就绪期间停止会取消轮询并回到 stopped', () async {
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(ready: false),
      pollInterval: const Duration(milliseconds: 10),
      readyTimeout: const Duration(seconds: 5),
    );
    final startFuture = runtime.start(
      profile: _profile('a'),
      pythonExecutable: '',
      directories: _directories(),
      password: 'secret',
    );
    final expectation = expectLater(
      startFuture,
      throwsA(isA<LocalInstanceCancelledException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.starting);
    await runtime.stop('a');
    await expectation;
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.stopped);
    expect(calls.where((call) => call.method == 'stopInstance'), isNotEmpty);
    await runtime.dispose();
  });

  test('重置 WebUI 密码统一由 Dart 写认证文件且不经过原生通道', () async {
    final runtime = AndroidLocalInstanceRuntime(
      healthChecker: _FakeHealthChecker(),
    );
    final profile = _profile('a');
    final authPath = LocalInstancePaths(profile.local!).authPath;
    await LocalWebUiAuth.ensureAuthFile(path: authPath, password: 'old-secret');

    await runtime.resetWebUiPassword(profile: profile, password: 'new-secret');
    final updated = jsonDecode(await File(authPath).readAsString());
    expect(LocalWebUiAuth.verifyPassword('new-secret', updated), isTrue);
    expect(LocalWebUiAuth.verifyPassword('old-secret', updated), isFalse);
    expect(calls, isEmpty);

    await expectLater(
      runtime.resetWebUiPassword(profile: profile, password: ''),
      throwsA(isA<LocalInstanceException>()),
    );

    final releaseProfile = InstanceProfile(
      id: 'release',
      name: '发布成品',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: const LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '',
        instanceDir: '/inst/release',
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: '/inst/release/runtime/OlivOS',
      ),
    );
    await expectLater(
      runtime.resetWebUiPassword(profile: releaseProfile, password: 'x'),
      throwsA(isA<LocalInstanceException>()),
    );

    final failingProfile = _profile('fail');
    final dataPath = p.join(failingProfile.local!.instanceDir, 'data');
    await Directory(p.dirname(dataPath)).create(recursive: true);
    await File(dataPath).writeAsString('not a directory');
    await expectLater(
      runtime.resetWebUiPassword(
        profile: failingProfile,
        password: 'new-secret',
      ),
      throwsA(
        isA<LocalInstanceException>().having(
          (error) => error.message,
          'message',
          contains('重置本地实例登录凭证失败'),
        ),
      ),
    );
    await runtime.dispose();
  });
}
