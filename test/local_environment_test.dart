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
  });

  test('各平台依赖组合与 Python 选择解析', () {
    expect(dependencyExtrasForPlatform(isWindows: true), ['win', 'extend']);
    expect(dependencyExtrasForPlatform(isWindows: false), ['extend']);
    expect(
      buildSourceRequirement(r'D:\src\1.0.8-beta.10', isWindows: true),
      r'D:\src\1.0.8-beta.10[win,extend]',
    );
    expect(
      buildSourceRequirement('/opt/src/1.0.8-beta.10', isWindows: false),
      '/opt/src/1.0.8-beta.10[extend]',
    );
    expect(managedPythonTag('3.11'), 'managed:3.11');
    expect(managedPythonVersion('managed:3.12'), '3.12');
    expect(managedPythonVersion('managed:'), isNull);
    expect(managedPythonVersion('/usr/bin/python3'), isNull);
    expect(isSystemPythonSelection('/usr/bin/python3'), isTrue);
    expect(isSystemPythonSelection('managed:3.11'), isFalse);
  });
}
