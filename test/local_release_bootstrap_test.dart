import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/data/local_release_bootstrap.dart';
import 'package:olivos_companion/data/local_webui_auth.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;

void main() {
  LocalInstancePaths pathsIn(Directory root) {
    return LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '',
        instanceDir: root.path,
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
      ),
    );
  }

  test('生成最小配置、关闭自动更新检查并写入兼容的 WebUI 认证', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-boot-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsIn(temp);

    await const LocalReleaseBootstrap().prepare(
      paths: paths,
      port: 20480,
      password: 'test-password-123',
      language: 'zh-CN',
    );

    expect(Directory(paths.logsDirectory).existsSync(), isTrue);
    expect(File(paths.basicConfPath).existsSync(), isFalse);
    final config = jsonDecode(
      await File(paths.patchConfPath).readAsString(),
    ) as Map<String, dynamic>;
    expect(config['system']['name'], 'OlivOS');
    expect(config['system']['language'], 'zh-CN');
    expect(config['models']['OlivOS_update_check']['enable'], isFalse);

    final authRecord = jsonDecode(await File(paths.authPath).readAsString());
    expect(
      LocalWebUiAuth.verifyPassword('test-password-123', authRecord),
      isTrue,
    );
    expect(LocalWebUiAuth.verifyPassword('wrong', authRecord), isFalse);
  });

  test('prepare 保留已有的 basic.json 不生成也不修改', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-boot-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsIn(temp);
    await Directory(paths.confDirectory).create(recursive: true);
    await File(paths.basicConfPath).writeAsString('{"custom":true}');

    await const LocalReleaseBootstrap().prepare(
      paths: paths,
      port: 20480,
      password: 'test-password-123',
    );

    expect(await File(paths.basicConfPath).readAsString(), '{"custom":true}');
  });

  test('保留已有配置字段并关闭自动更新检查', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-boot-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsIn(temp);
    await Directory(paths.confDirectory).create(recursive: true);
    await File(paths.patchConfPath).writeAsString(
      jsonEncode({
        'system': {'name': '我的实例', 'language': 'en-US'},
        'custom': {'keep': true},
        'models': {
          'OlivOS_update_check': {'enable': true, 'channel': 'stable'},
          'other': {'value': 1},
        },
      }),
    );

    await const LocalReleaseBootstrap().prepare(
      paths: paths,
      port: 20481,
      password: 'test-password-123',
    );

    final config = jsonDecode(
      await File(paths.patchConfPath).readAsString(),
    ) as Map<String, dynamic>;
    expect(config['system']['name'], '我的实例');
    expect(config['system']['language'], 'en-US');
    expect(config['custom'], {'keep': true});
    expect(config['models']['OlivOS_update_check']['enable'], isFalse);
    expect(config['models']['OlivOS_update_check']['channel'], 'stable');
    expect(config['models']['other'], {'value': 1});
  });

  test('已有认证匹配时保留，不匹配或损坏时重置', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-boot-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsIn(temp);
    await Directory(paths.confDirectory).create(recursive: true);
    await LocalWebUiAuth.ensureAuthFile(
      path: paths.authPath,
      password: 'managed-password',
    );
    final original = await File(paths.authPath).readAsString();

    await const LocalReleaseBootstrap().prepare(
      paths: paths,
      port: 20480,
      password: 'managed-password',
    );
    expect(await File(paths.authPath).readAsString(), original);

    await const LocalReleaseBootstrap().prepare(
      paths: paths,
      port: 20480,
      password: 'new-password',
    );
    final updated = await File(paths.authPath).readAsString();
    expect(updated, isNot(original));
    final updatedRecord = jsonDecode(updated);
    expect(
      LocalWebUiAuth.verifyPassword('new-password', updatedRecord),
      isTrue,
    );
    expect(
      LocalWebUiAuth.verifyPassword('managed-password', updatedRecord),
      isFalse,
    );

    await File(paths.authPath).writeAsString('{broken');
    await const LocalReleaseBootstrap().prepare(
      paths: paths,
      port: 20480,
      password: 'new-password',
    );
    final repaired = jsonDecode(await File(paths.authPath).readAsString());
    expect(LocalWebUiAuth.verifyPassword('new-password', repaired), isTrue);
    expect(File('${paths.authPath}.tmp').existsSync(), isFalse);
  });

  test('端口超出范围时拒绝准备', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-boot-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsIn(temp);

    await expectLater(
      const LocalReleaseBootstrap().prepare(
        paths: paths,
        port: 70000,
        password: 'password',
      ),
      throwsArgumentError,
    );
    expect(
      File(p.join(paths.confDirectory, 'config.json')).existsSync(),
      isFalse,
    );
  });
}
