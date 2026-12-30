import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/data/auth_service.dart';
import 'package:olivos_companion/data/instance_version_service.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;

const _infoApiFixture = """
OlivOS_Version = '1.0.9'
OlivOS_SVN = 309
OlivOS_Version_Slogan = '肃正协议'
OlivOS_Version_Short = '%s(%s)' % (OlivOS_Version, str(OlivOS_SVN))
OlivOS_Version_Title = '%s(%s) - %s' % (OlivOS_Version, str(OlivOS_SVN), OlivOS_Version_Slogan)
""";

void main() {
  test('解析源码 infoAPI.py 中的版本与格言', () {
    final version = parseSourceInfoApi(_infoApiFixture);
    expect(version?.version, '1.0.9(309)');
    expect(version?.slogan, '肃正协议');

    final noSlogan = parseSourceInfoApi(
      "OlivOS_Version = '1.0.8'\nOlivOS_SVN = 300\nOlivOS_Version_Slogan = ''\n",
    );
    expect(noSlogan?.version, '1.0.8(300)');
    expect(noSlogan?.slogan, isNull);

    expect(parseSourceInfoApi('not python info'), isNull);
  });

  test('解析发布成品 --version 输出', () {
    final version = parseCliVersionOutput('OlivOS 1.0.9(309) - 肃正协议\n');
    expect(version?.version, '1.0.9(309)');
    expect(version?.slogan, '肃正协议');

    final noSlogan = parseCliVersionOutput('OlivOS 1.0.8(300)');
    expect(noSlogan?.version, '1.0.8(300)');
    expect(noSlogan?.slogan, isNull);

    expect(parseCliVersionOutput('unrelated output'), isNull);
    expect(parseCliVersionOutput(''), isNull);
  });

  test('本地源码实例从源码快照读取版本且不访问网络', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-local-version-');
    addTearDown(() => temp.delete(recursive: true));
    final sourceDir = p.join(temp.path, 'sources', '1.0.9');
    final infoFile = File(
      p.join(sourceDir, 'OlivOS', 'core', 'info', 'infoAPI.py'),
    );
    await infoFile.parent.create(recursive: true);
    await infoFile.writeAsString(_infoApiFixture);

    final requests = <Uri>[];
    final authService = AuthService(
      client: MockClient((request) async {
        requests.add(request.url);
        return http.Response('unexpected', 500);
      }),
    );
    final fetcher = InstanceVersionFetcher(authService: authService);
    final profile = InstanceProfile(
      id: 'local-1',
      name: '本地实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.9',
        sourceDir: sourceDir,
        instanceDir: p.join(temp.path, 'instances', 'local-1'),
        port: 20480,
      ),
    );

    final version = await fetcher.fetch(profile);
    expect(version?.version, '1.0.9(309)');
    expect(version?.slogan, '肃正协议');
    expect(requests, isEmpty);
    expect(
      profile
          .copyWith(version: version?.version, versionSlogan: version?.slogan)
          .displayName,
      '本地实例 · 1.0.9(309) - 肃正协议',
    );
  });

  test('本地发布成品实例通过 --version 读取版本且不访问网络', () async {
    final temp = await Directory.systemTemp.createTemp(
      'olivos-release-version-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final instanceDir = p.join(temp.path, 'instances', 'release-1');
    final executable = File(p.join(instanceDir, 'runtime', 'OlivOS'));
    await executable.parent.create(recursive: true);
    await executable.writeAsBytes([1, 2, 3]);

    final requests = <Uri>[];
    var invokedPath = '';
    var invokedCwd = '';
    final fetcher = InstanceVersionFetcher(
      isWindows: false,
      authService: AuthService(
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response('unexpected', 500);
        }),
      ),
      localCommandRunner: (path, workingDirectory) async {
        invokedPath = path;
        invokedCwd = workingDirectory;
        return 'OlivOS 1.0.9(309) - 肃正协议\n';
      },
    );
    final profile = InstanceProfile(
      id: 'release-1',
      name: '发布实例',
      baseUrl: 'http://127.0.0.1:20481',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.9',
        sourceDir: '',
        instanceDir: instanceDir,
        port: 20481,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: executable.path,
      ),
    );

    final version = await fetcher.fetch(profile);
    expect(version?.version, '1.0.9(309)');
    expect(version?.slogan, '肃正协议');
    expect(invokedPath, executable.path);
    expect(invokedCwd, instanceDir);
    expect(requests, isEmpty);
  });

  test('远程实例仍通过 /api/health 获取版本', () async {
    final requests = <Uri>[];
    final fetcher = InstanceVersionFetcher(
      authService: AuthService(
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response(
            jsonEncode({
              'status': 'OK',
              'version': '1.0.9(309)',
              'version_slogan': '肃正协议',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ),
    );
    const profile = InstanceProfile(
      id: 'remote-1',
      name: '远程实例',
      baseUrl: 'http://192.168.1.10:20480',
    );

    final version = await fetcher.fetch(profile);
    expect(version?.version, '1.0.9(309)');
    expect(version?.slogan, '肃正协议');
    expect(requests.single.toString(), 'http://192.168.1.10:20480/api/health');
  });

  test('本地发布成品可执行文件缺失时返回 null 且不执行命令', () async {
    final temp = await Directory.systemTemp.createTemp(
      'olivos-release-missing-',
    );
    addTearDown(() => temp.delete(recursive: true));
    var invoked = false;
    final fetcher = InstanceVersionFetcher(
      isWindows: false,
      localCommandRunner: (path, workingDirectory) async {
        invoked = true;
        return null;
      },
    );
    final profile = InstanceProfile(
      id: 'release-1',
      name: '发布实例',
      baseUrl: 'http://127.0.0.1:20481',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.9',
        sourceDir: '',
        instanceDir: p.join(temp.path, 'instances', 'release-1'),
        port: 20481,
        runtimeMode: LocalRuntimeMode.release,
      ),
    );

    expect(await fetcher.fetch(profile), isNull);
    expect(invoked, isFalse);
  });

  test('发布成品版本命令默认超时足以覆盖 PyInstaller 启动解压', () {
    final fetcher = InstanceVersionFetcher();
    expect(
      fetcher.localCommandTimeout,
      greaterThanOrEqualTo(const Duration(seconds: 30)),
    );
  });
}
