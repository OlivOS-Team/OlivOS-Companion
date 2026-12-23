import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/local_environment.dart';
import 'package:olivos_companion/data/network_client.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

void main() {
  LocalDirectories directoriesAt(Directory root) {
    return LocalDirectories(
      root: root,
      sources: Directory(p.join(root.path, 'sources')),
      instances: Directory(p.join(root.path, 'instances')),
      runtimes: Directory(p.join(root.path, 'runtimes')),
      cache: Directory(p.join(root.path, 'cache')),
    );
  }

  test('子进程环境把缓存与临时目录重定向到配置根', () {
    final root = Directory(r'D:\OlivOS');
    final directories = directoriesAt(root);

    final env = buildLocalInstanceEnvironment(directories: directories);

    expect(env['PYTHONUTF8'], '1');
    expect(env['PYTHONUNBUFFERED'], '1');
    expect(env['UV_CACHE_DIR'], p.join(root.path, 'cache', 'uv'));
    expect(env.containsKey('UV_PYTHON_INSTALL_DIR'), isFalse);
    expect(env.containsKey('UV_PYTHON_INSTALL_MIRROR'), isFalse);
    expect(env['PIP_CACHE_DIR'], p.join(root.path, 'cache', 'pip'));
    expect(env['TMP'], p.join(root.path, 'cache', 'tmp'));
    expect(env['TEMP'], p.join(root.path, 'cache', 'tmp'));
    expect(env['TMPDIR'], p.join(root.path, 'cache', 'tmp'));
    expect(env.containsKey('HTTP_PROXY'), isFalse);
  });

  test('子进程环境注入代理与绕过列表', () {
    final root = Directory(r'D:\OlivOS');
    final directories = directoriesAt(root);

    final env = buildLocalInstanceEnvironment(
      directories: directories,
      network: const NetworkSettings(
        proxyMode: ProxyMode.manual,
        proxyUrl: 'http://user:p%40ss@127.0.0.1:7890',
      ),
      proxyEndpoint: ProxyEndpoint.parse('http://user:p%40ss@127.0.0.1:7890'),
    );

    expect(env['HTTP_PROXY'], 'http://user:p%40ss@127.0.0.1:7890');
    expect(env['HTTPS_PROXY'], 'http://user:p%40ss@127.0.0.1:7890');
    expect(env['ALL_PROXY'], 'http://user:p%40ss@127.0.0.1:7890');
    expect(env['NO_PROXY'], NetworkSettings.defaultProxyBypass);
    expect(env['no_proxy'], NetworkSettings.defaultProxyBypass);
  });

  test('选择代理站时不注入 uv 托管 Python 相关变量', () {
    final directories = directoriesAt(Directory(r'D:\OlivOS'));

    final proxied = buildLocalInstanceEnvironment(
      directories: directories,
      network: const NetworkSettings(downloadSourceId: 'gh-proxy-com'),
    );
    expect(proxied.containsKey('UV_PYTHON_INSTALL_DIR'), isFalse);
    expect(proxied.containsKey('UV_PYTHON_INSTALL_MIRROR'), isFalse);

    final direct = buildLocalInstanceEnvironment(directories: directories);
    expect(direct.containsKey('UV_PYTHON_INSTALL_DIR'), isFalse);
    expect(direct.containsKey('UV_PYTHON_INSTALL_MIRROR'), isFalse);
  });

  test('配置 PyPI 镜像后按 uv/pip 约定注入索引地址', () {
    final directories = directoriesAt(Directory(r'D:\OlivOS'));

    final env = buildLocalInstanceEnvironment(
      directories: directories,
      network: const NetworkSettings(
        pypiIndexUrl: 'https://pypi.tuna.tsinghua.edu.cn/simple',
      ),
    );

    expect(env['UV_DEFAULT_INDEX'], 'https://pypi.tuna.tsinghua.edu.cn/simple');
    expect(env['UV_INDEX_URL'], 'https://pypi.tuna.tsinghua.edu.cn/simple');
    expect(env['PIP_INDEX_URL'], 'https://pypi.tuna.tsinghua.edu.cn/simple');
    final noMirror = buildLocalInstanceEnvironment(directories: directories);
    expect(noMirror.containsKey('UV_DEFAULT_INDEX'), isFalse);
  });

  test('启动参数包含 --booter 与 --no-gui 及相对配置路径', () {
    final paths = LocalInstancePaths(
      const LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
        instanceDir: r'D:\OlivOS\instances\local-1',
        port: 20480,
      ),
    );

    final args = buildOlivOSStartArguments(
      sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
      paths: paths,
    );

    expect(args.first, '-u');
    expect(args[1], p.join(r'D:\OlivOS\sources\1.0.8-beta.10', 'main.py'));
    expect(args, containsAll(<String>['--booter', '--no-gui']));
    expect(args, containsAll(<String>['./conf/basic.json']));
    expect(args, containsAll(<String>['./conf/config.json']));
    expect(args, isNot(contains('--lang')));
    expect(
      buildOlivOSStartArguments(
        sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
        paths: paths,
        language: 'zh-CN',
      ),
      [...args, '--lang', 'zh-CN'],
    );
  });

  test('源码实例环境变量同样设置 WebUI 监听地址、端口与语言', () {
    final directories = directoriesAt(Directory(r'D:\OlivOS'));

    final env = buildSourceInstanceEnvironment(
      directories: directories,
      port: 20999,
      language: 'zh-CN',
    );

    expect(env['OLIVOS_WEBUI_HOST'], '127.0.0.1');
    expect(env['OLIVOS_WEBUI_PORT'], '20999');
    expect(env['OLIVOS_LANGUAGE'], 'zh-CN');
    expect(env['UV_CACHE_DIR'], p.join(r'D:\OlivOS', 'cache', 'uv'));

    final noLanguage = buildSourceInstanceEnvironment(
      directories: directories,
      port: 20480,
    );
    expect(noLanguage.containsKey('OLIVOS_LANGUAGE'), isFalse);
    expect(noLanguage['OLIVOS_WEBUI_PORT'], '20480');
  });

  test('发布成品启动参数包含 --no-gui 与相对配置路径，可按需附带语言', () {
    final base = buildOlivOSReleaseStartArguments();
    expect(base, [
      '--no-gui',
      '--basic-conf',
      './conf/basic.json',
      '--patch-conf',
      './conf/config.json',
    ]);
    expect(buildOlivOSReleaseStartArguments(language: 'zh-CN'), [
      ...base,
      '--lang',
      'zh-CN',
    ]);
    expect(buildOlivOSReleaseStartArguments(language: '  '), base);
  });

  test('发布成品环境变量设置 WebUI 监听地址、端口与语言', () {
    final directories = directoriesAt(Directory(r'D:\OlivOS'));

    final env = buildReleaseInstanceEnvironment(
      directories: directories,
      port: 20999,
      language: 'zh-CN',
    );

    expect(env['OLIVOS_WEBUI_HOST'], '127.0.0.1');
    expect(env['OLIVOS_WEBUI_PORT'], '20999');
    expect(env['OLIVOS_LANGUAGE'], 'zh-CN');
    expect(env['UV_CACHE_DIR'], p.join(r'D:\OlivOS', 'cache', 'uv'));

    final noLanguage = buildReleaseInstanceEnvironment(
      directories: directories,
      port: 20480,
    );
    expect(noLanguage.containsKey('OLIVOS_LANGUAGE'), isFalse);
    expect(noLanguage['OLIVOS_WEBUI_PORT'], '20480');
  });

  test('清理 _MEI 临时目录时只删除匹配目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-mei-');
    addTearDown(() => temp.delete(recursive: true));
    final staleOne = Directory(p.join(temp.path, '_MEI12345'));
    await staleOne.create(recursive: true);
    await File(p.join(staleOne.path, 'lib.bin')).writeAsString('x');
    final staleTwo = Directory(p.join(temp.path, '_MEIabcde'));
    await staleTwo.create(recursive: true);
    final keepDir = Directory(p.join(temp.path, 'keep'));
    await keepDir.create(recursive: true);
    final keepFile = File(p.join(temp.path, '_MEI_not_a_dir'));
    await keepFile.writeAsString('keep');

    await cleanupMeiTempDirectories(temp.path);

    expect(await staleOne.exists(), isFalse);
    expect(await staleTwo.exists(), isFalse);
    expect(await keepDir.exists(), isTrue);
    expect(await keepFile.exists(), isTrue);
    await cleanupMeiTempDirectories(p.join(temp.path, 'missing'));
  });

  test('源码依赖 extras 按 pyproject 格式区分新旧版本', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-env-');
    addTearDown(() => temp.delete(recursive: true));

    final merged = Directory(p.join(temp.path, 'merged'));
    await merged.create(recursive: true);
    await File(p.join(merged.path, 'pyproject.toml')).writeAsString('''
[project]
name = "olivos"
dependencies = [
    "Flask",
    "pywin32; sys_platform == 'win32' and platform_python_implementation != 'PyPy'",
    "pywin32-ctypes; sys_platform == 'win32' and platform_python_implementation == 'PyPy'",
]

[project.optional-dependencies]
extend = [
    "lxml",
]
''');
    expect(dependencyExtrasForSource(sourceDir: merged.path, isWindows: true), [
      'extend',
    ]);
    expect(
      dependencyExtrasForSource(sourceDir: merged.path, isWindows: false),
      ['extend'],
    );
    expect(
      buildSourceRequirement(merged.path, extras: const ['extend']),
      '${merged.path}[extend]',
    );

    final legacy = Directory(p.join(temp.path, 'legacy'));
    await legacy.create(recursive: true);
    await File(p.join(legacy.path, 'pyproject.toml')).writeAsString('''
[project]
name = "olivos"
dependencies = [
    "Flask",
]

[project.optional-dependencies]
win = [
    "pywin32",
]
extend = [
    "lxml",
]
''');
    expect(dependencyExtrasForSource(sourceDir: legacy.path, isWindows: true), [
      'win',
      'extend',
    ]);
    expect(
      dependencyExtrasForSource(sourceDir: legacy.path, isWindows: false),
      ['extend'],
    );
    expect(
      buildSourceRequirement(legacy.path, extras: const ['win', 'extend']),
      '${legacy.path}[win,extend]',
    );

    final missing = Directory(p.join(temp.path, 'missing'));
    await missing.create(recursive: true);
    expect(
      dependencyExtrasForSource(sourceDir: missing.path, isWindows: true),
      ['win', 'extend'],
    );

    final unrecognized = Directory(p.join(temp.path, 'unrecognized'));
    await unrecognized.create(recursive: true);
    await File(p.join(unrecognized.path, 'pyproject.toml'))
        .writeAsString('test');
    expect(
      dependencyExtrasForSource(sourceDir: unrecognized.path, isWindows: true),
      ['win', 'extend'],
    );
  });

  test('Python 选择解析', () {
    expect(managedPythonTag('3.11'), 'managed:3.11');
    expect(managedPythonVersion('managed:3.12'), '3.12');
    expect(managedPythonVersion('managed:'), isNull);
    expect(managedPythonVersion('/usr/bin/python3'), isNull);
    expect(isSystemPythonSelection('/usr/bin/python3'), isTrue);
    expect(isSystemPythonSelection('managed:3.11'), isFalse);
  });
}
