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
}
