import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/core/platform_capabilities.dart';
import 'package:olivos_companion/data/android_local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/models/instance_profile.dart';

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

InstanceProfile _profile(String id, {int port = 20480}) {
  return InstanceProfile(
    id: id,
    name: id,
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          return true;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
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
    expect(args['sourceDir'], '/src');
    expect(args['instanceDir'], '/inst/a');
    expect(args['port'], 20480);
    expect(args['password'], 'secret');
    expect(args['language'], 'zh-CN');

    await runtime.stop('a');
    expect(runtime.stateOf('a').status, LocalInstanceStateStatus.stopped);
    expect(calls.last.method, 'stopInstance');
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
}
