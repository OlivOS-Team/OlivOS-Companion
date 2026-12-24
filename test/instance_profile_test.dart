import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/models/instance_profile.dart';

import 'support/test_fixtures.dart';

void main() {
  test('displayName 拼出版本号和版本名', () {
    const profile = InstanceProfile(
      id: testInstanceName,
      name: testInstanceName,
      baseUrl: testBaseUrl,
      version: testWebUiVersion,
      versionSlogan: testWebUiSlogan,
    );

    expect(
      profile.displayName,
      '$testInstanceName · $testWebUiVersion - $testWebUiSlogan',
    );
  });

  test('没有缓存版本时只显示名称', () {
    const profile = InstanceProfile(
      id: testInstanceName,
      name: testInstanceName,
      baseUrl: testBaseUrl,
    );

    expect(profile.displayName, testInstanceName);
  });

  test('JSON 往返保留版本缓存', () {
    const profile = InstanceProfile(
      id: testInstanceName,
      name: testInstanceName,
      baseUrl: testBaseUrl,
      version: testWebUiVersion,
      versionSlogan: testWebUiSlogan,
    );

    final restored = InstanceProfile.fromJson(
      Map<String, dynamic>.from(profile.toJson()),
    );

    expect(restored.version, testWebUiVersion);
    expect(restored.versionSlogan, testWebUiSlogan);
    expect(restored.kind, InstanceKind.remote);
    expect(restored.isLocal, isFalse);
  });

  test('旧版 JSON 没有 kind 时默认为远端实例', () {
    final restored = InstanceProfile.fromJson(<String, dynamic>{
      'id': testInstanceName,
      'name': testInstanceName,
      'baseUrl': testBaseUrl,
    });

    expect(restored.kind, InstanceKind.remote);
    expect(restored.local, isNull);
  });

  test('本地实例配置可往返序列化', () {
    const profile = InstanceProfile(
      id: 'local-1',
      name: '本地实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
        instanceDir: r'D:\OlivOS\instances\local-1',
        port: 20480,
        python: 'managed:3.11',
      ),
    );

    final restored = InstanceProfile.fromJson(
      Map<String, dynamic>.from(profile.toJson()),
    );

    expect(restored.kind, InstanceKind.local);
    expect(restored.isLocal, isTrue);
    expect(restored.local?.tag, '1.0.8-beta.10');
    expect(restored.local?.sourceDir, r'D:\OlivOS\sources\1.0.8-beta.10');
    expect(restored.local?.instanceDir, r'D:\OlivOS\instances\local-1');
    expect(restored.local?.port, 20480);
    expect(restored.local?.python, 'managed:3.11');
  });

  test('本地实例配置缺少必填字段时抛出格式错误', () {
    expect(
      () => LocalInstanceConfig.fromJson(<String, dynamic>{
        'tag': '1.0.8-beta.10',
        'port': 20480,
      }),
      throwsFormatException,
    );
  });

  test('旧版本地配置默认按源码方式解析', () {
    final config = LocalInstanceConfig.fromJson(<String, dynamic>{
      'tag': '1.0.8-beta.10',
      'sourceDir': r'D:\OlivOS\sources\1.0.8-beta.10',
      'instanceDir': r'D:\OlivOS\instances\local-1',
      'port': 20480,
    });

    expect(config.runtimeMode, LocalRuntimeMode.source);
    expect(config.isRelease, isFalse);
    expect(config.executablePath, isNull);
  });

  test('发布成品配置可往返序列化且允许缺少源码目录', () {
    const config = LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '',
      instanceDir: '/inst',
      port: 20480,
      runtimeMode: LocalRuntimeMode.release,
      executablePath: '/inst/runtime/OlivOS',
    );

    final restored = LocalInstanceConfig.fromJson(
      Map<String, dynamic>.from(config.toJson()),
    );

    expect(restored.runtimeMode, LocalRuntimeMode.release);
    expect(restored.isRelease, isTrue);
    expect(restored.sourceDir, '');
    expect(restored.executablePath, '/inst/runtime/OlivOS');
  });

  test('发布成品配置允许省略可执行路径并由实例目录推导', () {
    final config = LocalInstanceConfig.fromJson(<String, dynamic>{
      'tag': '1.0.8-beta.10',
      'instanceDir': '/inst',
      'port': 20480,
      'runtimeMode': 'release',
    });

    expect(config.runtimeMode, LocalRuntimeMode.release);
    expect(config.sourceDir, '');
    expect(config.executablePath, isNull);
    expect(config.toJson().containsKey('executablePath'), isFalse);
  });

  test('copyWith 支持清空可执行路径', () {
    const config = LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '',
      instanceDir: '/inst',
      port: 20480,
      runtimeMode: LocalRuntimeMode.release,
      executablePath: '/inst/runtime/OlivOS',
    );

    final cleared = config.copyWith(executablePath: null);

    expect(cleared.executablePath, isNull);
    expect(config.executablePath, '/inst/runtime/OlivOS');
  });

  test('滚动版本配置可往返序列化并支持清空 commitSha', () {
    const config = LocalInstanceConfig(
      tag: 'main',
      commitSha: '0123456789abcdef0123456789abcdef01234567',
      sourceDir: '/sources/main@0123456789abcdef0123456789abcdef01234567',
      instanceDir: '/inst/main',
      port: 20480,
    );
    expect(config.isRollingVersion, isTrue);

    final restored = LocalInstanceConfig.fromJson(
      Map<String, dynamic>.from(config.toJson()),
    );
    expect(restored.tag, 'main');
    expect(restored.commitSha, '0123456789abcdef0123456789abcdef01234567');
    expect(restored.isRollingVersion, isTrue);

    final cleared = restored.copyWith(tag: '1.0.8', commitSha: null);
    expect(cleared.commitSha, isNull);
    expect(cleared.toJson().containsKey('commitSha'), isFalse);

    final legacy = LocalInstanceConfig.fromJson(<String, dynamic>{
      'tag': 'main',
      'sourceDir': '/sources/main@sha',
      'instanceDir': '/inst/main',
      'port': 20480,
    });
    expect(legacy.commitSha, isNull);
    expect(legacy.isRollingVersion, isTrue);
  });

  test('本地实例配置往返保留自动启动设置', () {
    const profile = InstanceProfile(
      id: 'local-auto',
      name: '自动启动实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: r'D:\OlivOS\sources.0.8-beta.10',
        instanceDir: r'D:\OlivOS\instances\local-auto',
        port: 20480,
        autoStart: true,
      ),
    );

    final json = Map<String, dynamic>.from(profile.toJson());
    expect((json['local'] as Map)['autoStart'], isTrue);
    final restored = InstanceProfile.fromJson(json);
    expect(restored.local!.autoStart, isTrue);

    final legacy = Map<String, dynamic>.from(json);
    final legacyLocal = Map<String, dynamic>.from(legacy['local'] as Map)
      ..remove('autoStart');
    legacy['local'] = legacyLocal;
    expect(InstanceProfile.fromJson(legacy).local!.autoStart, isFalse);
  });
}
