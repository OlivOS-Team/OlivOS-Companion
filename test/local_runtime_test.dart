import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/local_runtime.dart';
import 'package:olivos_companion/data/pypy_runtime.dart';
import 'package:olivos_companion/data/process_command.dart';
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

  LocalInstancePaths pathsFor(
    Directory root, {
    String tag = '1.0.8-beta.10',
    String python = LocalInstanceConfig.defaultPython,
  }) {
    return LocalInstancePaths(
      LocalInstanceConfig(
        tag: tag,
        sourceDir: p.join(root.path, 'sources', tag),
        instanceDir: p.join(root.path, 'instances', 'local-1'),
        port: 20480,
        python: python,
      ),
    );
  }

  test('已存在的 venv 复用并安装依赖，标记匹配时跳过重复安装', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await File(venvPython).create(recursive: true);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(p.join(paths.config.sourceDir, 'pyproject.toml'))
        .writeAsString('test');
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'pip') {
          final requirement = command.arguments.last;
          final buildPath = requirement.substring(
            0,
            requirement.length - '[extend]'.length,
          );
          expect(
            File(p.join(buildPath, 'pyproject.toml')).existsSync(),
            isTrue,
          );
          expect(
            buildPath.startsWith(p.join(directories.cache.path, 'build')),
            isTrue,
          );
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    final python = await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(python, venvPython);
    expect(commands, hasLength(1));
    expect(commands.single.executable, '/fake/uv');
    expect(commands.single.arguments, hasLength(5));
    expect(commands.single.arguments.take(4), [
      'pip',
      'install',
      '--python',
      venvPython,
    ]);
    expect(commands.single.arguments.last, endsWith('[extend]'));
    expect(commands.single.workingDirectory, isNull);
    expect(
      commands.single.environment?['UV_CACHE_DIR'],
      p.join(directories.cache.path, 'uv'),
    );
    final marker = File(p.join(paths.venvDirectory, '.deps.json'));
    expect(marker.existsSync(), isTrue);
    final markerJson = jsonDecode(await marker.readAsString());
    expect(markerJson['tag'], paths.config.tag);
    expect(markerJson['requirement'], '${paths.config.sourceDir}[extend]');
    expect(
      Directory(paths.config.sourceDir)
          .listSync()
          .map((e) => p.basename(e.path)),
      ['pyproject.toml'],
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );
    expect(commands, hasLength(1));

    final changed = pathsFor(temp, tag: '1.0.8-beta.11');
    await Directory(changed.config.sourceDir).create(recursive: true);
    await File(p.join(changed.config.sourceDir, 'pyproject.toml'))
        .writeAsString('test');
    await runtime.prepareEnvironment(
      paths: changed,
      config: changed.config,
      directories: directories,
    );
    expect(commands, hasLength(2));
  });

  test('托管 Python 直接下载校验 python-build-standalone 并创建 venv', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    final archive = Archive()
      ..add(ArchiveFile.bytes('python/bin/python3', [1, 2, 3]))
      ..add(ArchiveFile.string('python/pyvenv.cfg', 'home = /unused\n'));
    final gzBytes = GZipEncoder().encodeBytes(
      TarEncoder().encodeBytes(archive),
    );
    final digest = sha256.convert(gzBytes).toString();
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      if (request.url.host == 'api.github.com') {
        return http.Response(
          jsonEncode({
            'tag_name': '20261215',
            'assets': [
              {
                'name': 'cpython-3.11.18+20261215-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz',
                'browser_download_url': 'https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.11.18%2B20261215-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz',
                'digest': 'sha256:$digest',
              },
            ],
          }),
          200,
        );
      }
      if (request.url.host == 'github.com') {
        return http.Response.bytes(gzBytes, 200);
      }
      return http.Response('not found', 404);
    });
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      clientProvider: (_) async => client,
      executor: (command) async {
        commands.add(command);
        if (command.executable == 'chmod') {
          return ProcessResult(1, 0, '', '');
        }
        if (command.arguments.first == 'venv') {
          await File(venvPython).create(recursive: true);
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    final installedPython = File(
      p.join(
        directories.runtimes.path,
        'python',
        'python-3.11.18',
        'bin',
        'python3',
      ),
    );
    expect(installedPython.existsSync(), isTrue);
    expect(requests.map((uri) => uri.host).toList(), [
      'api.github.com',
      'github.com',
    ]);
    final uvCommands = commands
        .where((command) => command.executable == '/fake/uv')
        .toList();
    expect(uvCommands, hasLength(2));
    expect(uvCommands[0].arguments, [
      'venv',
      '--python',
      installedPython.path,
      paths.venvDirectory,
    ]);
    expect(
      uvCommands[0].environment?.containsKey('UV_PYTHON_INSTALL_DIR'),
      isFalse,
    );
    expect(uvCommands[1].arguments.take(4), [
      'pip',
      'install',
      '--python',
      venvPython,
    ]);
    expect(uvCommands[1].arguments.last, endsWith('[extend]'));
    expect(
      uvCommands[1].arguments.last,
      contains(p.join(directories.cache.path, 'build')),
    );
    expect(commands.any((command) => command.executable == 'chmod'), isTrue);

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );
    expect(requests, hasLength(2));
  });

  test('托管 Python 3.10 在最新 Release 无构建时回退到旧 Release', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp, python: 'managed:3.10');
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    final archive = Archive()
      ..add(ArchiveFile.bytes('python/bin/python3', [3, 2, 1]));
    final gzBytes = GZipEncoder().encodeBytes(
      TarEncoder().encodeBytes(archive),
    );
    final digest = sha256.convert(gzBytes).toString();
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      if (request.url.host == 'api.github.com') {
        if (request.url.path.endsWith('/releases/latest')) {
          return http.Response(
            jsonEncode({
              'tag_name': '20261215',
              'assets': [
                {
                  'name': 'cpython-3.11.18+20261215-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz',
                  'browser_download_url': 'https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.11.18%2B20261215-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz',
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/releases/tags/20261009')) {
          return http.Response(
            jsonEncode({
              'tag_name': '20261009',
              'assets': [
                {
                  'name': 'cpython-3.10.22+20261009-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz',
                  'browser_download_url': 'https://github.com/astral-sh/python-build-standalone/releases/download/20261009/cpython-3.10.22%2B20261009-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz',
                  'digest': 'sha256:$digest',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      }
      if (request.url.host == 'github.com') {
        return http.Response.bytes(gzBytes, 200);
      }
      return http.Response('not found', 404);
    });
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      clientProvider: (_) async => client,
      executor: (command) async {
        if (command.arguments.first == 'venv') {
          await File(venvPython).create(recursive: true);
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(
      requests.any(
        (uri) =>
            uri.host == 'api.github.com' &&
            uri.path.endsWith('/releases/tags/20261009'),
      ),
      isTrue,
    );
    final installedPython = File(
      p.join(
        directories.runtimes.path,
        'python',
        'python-3.10.22',
        'bin',
        'python3',
      ),
    );
    expect(installedPython.existsSync(), isTrue);
  });

  test('复用已有 venv 时把 pyvenv.cfg 的 home 从 junction 修复为真实目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(venvPython).create(recursive: true);
    final concretePython = File(
      p.join(
        directories.runtimes.path,
        'python',
        'cpython-3.11.18-linux-x86_64-gnu',
        'bin',
        'python3',
      ),
    );
    await concretePython.parent.create(recursive: true);
    await concretePython.create(recursive: true);
    final venvConfig = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
    await venvConfig.writeAsString(
      'home = ${p.join(directories.runtimes.path, 'python', 'cpython-3.11-linux-x86_64-gnu')}\n'
      'implementation = CPython\n',
    );
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(
      await venvConfig.readAsString(),
      contains('home = ${p.dirname(concretePython.path)}\n'),
    );
    expect(commands, hasLength(1));
    expect(commands.single.arguments.first, 'pip');
  });

  test('已存在具体托管 Python 时跳过下载并复用最高补丁版本', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    final older = File(
      p.join(
        directories.runtimes.path,
        'python',
        'cpython-3.11.9-linux-x86_64-gnu',
        'bin',
        'python3',
      ),
    );
    final newer = File(
      p.join(
        directories.runtimes.path,
        'python',
        'python-3.11.20',
        'bin',
        'python3',
      ),
    );
    await older.parent.create(recursive: true);
    await older.create(recursive: true);
    await newer.parent.create(recursive: true);
    await newer.create(recursive: true);
    var clientRequested = false;
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      clientProvider: (_) async {
        clientRequested = true;
        return MockClient((request) async => http.Response('unexpected', 500));
      },
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'venv') {
          await File(venvPython).create(recursive: true);
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(clientRequested, isFalse);
    expect(commands[0].arguments, [
      'venv',
      '--python',
      newer.path,
      paths.venvDirectory,
    ]);
    expect(commands[1].arguments.first, 'pip');
  });

  test('系统 Python 使用指定解释器创建 venv', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp, python: '/usr/bin/python3.11');
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'venv') {
          await File(venvPython).create(recursive: true);
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(commands.first.arguments, [
      'venv',
      '--python',
      '/usr/bin/python3.11',
      paths.venvDirectory,
    ]);
  });

  test('依赖安装失败时抛出异常', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    await File(paths.pythonExecutable(isWindows: false))
        .create(recursive: true);
    await Directory(paths.config.sourceDir).create(recursive: true);
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async => ProcessResult(1, 2, '', 'install failed'),
    );

    await expectLater(
      runtime.prepareEnvironment(
        paths: paths,
        config: paths.config,
        directories: directories,
      ),
      throwsA(
        isA<LocalRuntimeException>().having(
          (e) => e.message,
          'message',
          contains('install failed'),
        ),
      ),
    );
  });

  test('uv 发布资产名按平台与架构映射', () {
    expect(
      uvAssetName(isWindows: true, isMacOS: false, abi: Abi.windowsX64),
      'uv-x86_64-pc-windows-msvc.zip',
    );
    expect(
      uvAssetName(isWindows: true, isMacOS: false, abi: Abi.windowsArm64),
      'uv-aarch64-pc-windows-msvc.zip',
    );
    expect(
      uvAssetName(isWindows: false, isMacOS: true, abi: Abi.macosArm64),
      'uv-aarch64-apple-darwin.tar.gz',
    );
    expect(
      uvAssetName(isWindows: false, isMacOS: false, abi: Abi.linuxX64),
      'uv-x86_64-unknown-linux-gnu.tar.gz',
    );
    expect(
      () =>
          uvAssetName(isWindows: false, isMacOS: false, abi: Abi.androidArm64),
      throwsA(isA<LocalRuntimeException>()),
    );
  });

  test('使用网络默认设置时可构造运行时管理器', () {
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      executor: (_) async => ProcessResult(1, 0, '', ''),
    );
    expect(runtime, isNotNull);
    expect(const NetworkSettings().proxyMode, ProxyMode.system);
  });

  test('包管理：列出、安装、升级、卸载与导出 requirements', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-packages-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await File(venvPython).create(recursive: true);
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        if (command.arguments.length >= 2 &&
            command.arguments[0] == 'pip' &&
            command.arguments[1] == 'list') {
          return ProcessResult(
            1,
            0,
            '[{"name":"zeta","version":"1.0"},'
                '{"name":"Alpha","version":"2.0"}]',
            '',
          );
        }
        if (command.arguments.length >= 2 &&
            command.arguments[0] == 'pip' &&
            command.arguments[1] == 'freeze') {
          return ProcessResult(1, 0, 'Alpha==2.0\nzeta==1.0\n', '');
        }
        return ProcessResult(1, 0, '', '');
      },
    );
    const network = NetworkSettings(
      proxyMode: ProxyMode.direct,
      pypiIndexUrl: 'https://pypi.tuna.tsinghua.edu.cn/simple',
    );

    final packages = await runtime.listPackages(
      paths: paths,
      directories: directories,
      network: network,
    );
    expect(packages.map((p) => p.name), ['Alpha', 'zeta']);
    expect(packages.first.version, '2.0');
    expect(commands.last.arguments, [
      'pip',
      'list',
      '--python',
      venvPython,
      '--format',
      'json',
    ]);
    expect(
      commands.last.environment?['UV_DEFAULT_INDEX'],
      'https://pypi.tuna.tsinghua.edu.cn/simple',
    );

    final requirements = await runtime.exportRequirements(
      paths: paths,
      directories: directories,
      network: network,
    );
    expect(requirements, contains('Alpha==2.0'));

    await runtime.installPackage(
      paths: paths,
      directories: directories,
      network: network,
      specifier: 'requests==2.32.0',
    );
    expect(commands.last.arguments, [
      'pip',
      'install',
      '--python',
      venvPython,
      'requests==2.32.0',
    ]);

    await runtime.upgradePackage(
      paths: paths,
      directories: directories,
      network: network,
      specifier: 'requests',
    );
    expect(commands.last.arguments, [
      'pip',
      'install',
      '--python',
      venvPython,
      '--upgrade',
      'requests',
    ]);

    await runtime.uninstallPackage(
      paths: paths,
      directories: directories,
      network: network,
      package: 'zeta',
    );
    expect(commands.last.arguments, [
      'pip',
      'uninstall',
      '--python',
      venvPython,
      'zeta',
    ]);
  });

  test('目录大小计算递归统计文件字节数', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-size-');
    addTearDown(() => temp.delete(recursive: true));
    await Directory(p.join(temp.path, 'a')).create(recursive: true);
    await File(p.join(temp.path, 'a', 'x')).writeAsBytes([1, 2, 3]);
    await File(p.join(temp.path, 'y')).writeAsBytes([1, 2]);
    expect(await directorySizeBytes(temp), 5);
    expect(await directorySizeBytes(Directory(p.join(temp.path, 'none'))), 0);
  });

  test('Windows 源码按 pyproject 格式选择依赖 extras 并写入标记', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);

    final merged = LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.9',
        sourceDir: p.join(temp.path, 'sources', '1.0.9'),
        instanceDir: p.join(temp.path, 'instances', 'local-merged'),
        port: 20480,
        python: LocalInstanceConfig.defaultPython,
      ),
    );
    await Directory(merged.config.sourceDir).create(recursive: true);
    await File(p.join(merged.config.sourceDir, 'pyproject.toml'))
        .writeAsString('''
[project]
name = "olivos"
dependencies = [
    "pywin32; sys_platform == 'win32' and platform_python_implementation != 'PyPy'",
]

[project.optional-dependencies]
extend = []
''');
    await File(merged.pythonExecutable(isWindows: true))
        .create(recursive: true);

    final legacy = LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.8-beta.11',
        sourceDir: p.join(temp.path, 'sources', '1.0.8-beta.11'),
        instanceDir: p.join(temp.path, 'instances', 'local-legacy'),
        port: 20481,
        python: LocalInstanceConfig.defaultPython,
      ),
    );
    await Directory(legacy.config.sourceDir).create(recursive: true);
    await File(p.join(legacy.config.sourceDir, 'pyproject.toml'))
        .writeAsString('''
[project]
name = "olivos"
dependencies = ["Flask"]

[project.optional-dependencies]
win = ["pywin32"]
extend = []
''');
    await File(legacy.pythonExecutable(isWindows: true))
        .create(recursive: true);

    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: merged,
      config: merged.config,
      directories: directories,
    );
    expect(commands, hasLength(1));
    expect(commands.single.arguments.last, endsWith('[extend]'));
    expect(commands.single.arguments.last, isNot(endsWith('[win,extend]')));
    final mergedMarker = jsonDecode(
      await File(p.join(merged.venvDirectory, '.deps.json')).readAsString(),
    );
    expect(mergedMarker['requirement'], '${merged.config.sourceDir}[extend]');

    await runtime.prepareEnvironment(
      paths: legacy,
      config: legacy.config,
      directories: directories,
    );
    expect(commands, hasLength(2));
    expect(commands.last.arguments.last, endsWith('[win,extend]'));
    final legacyMarker = jsonDecode(
      await File(p.join(legacy.venvDirectory, '.deps.json')).readAsString(),
    );
    expect(
      legacyMarker['requirement'],
      '${legacy.config.sourceDir}[win,extend]',
    );

    await runtime.prepareEnvironment(
      paths: legacy,
      config: legacy.config,
      directories: directories,
    );
    expect(commands, hasLength(2));
  });

  test('uv 使用前检查最新版，过旧时下载覆盖，已是最新时跳过下载', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-uv-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(p.join(paths.config.sourceDir, 'pyproject.toml'))
        .writeAsString('''
[project]
name = "olivos"
dependencies = ["Flask"]

[project.optional-dependencies]
extend = []
''');
    await File(venvPython).create(recursive: true);
    final uvTarget = File(p.join(directories.runtimes.path, 'uv', 'uv'));
    await uvTarget.parent.create(recursive: true);
    await uvTarget.writeAsBytes([1, 1, 1]);

    final newUvBytes = [9, 8, 7];
    final archive = Archive()..add(ArchiveFile.bytes('uv/uv', newUvBytes));
    final gzBytes = GZipEncoder().encodeBytes(
      TarEncoder().encodeBytes(archive),
    );

    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      if (request.url.host == 'api.github.com' &&
          request.url.path.endsWith('/repos/astral-sh/uv/releases/latest')) {
        return http.Response(
          jsonEncode({
            'tag_name': '0.9.30',
            'assets': [
              {
                'name': 'uv-x86_64-unknown-linux-gnu.tar.gz',
                'browser_download_url': 'https://github.com/astral-sh/uv/releases/download/0.9.30/uv-x86_64-unknown-linux-gnu.tar.gz',
              },
            ],
          }),
          200,
        );
      }
      if (request.url.host == 'github.com') {
        return http.Response.bytes(gzBytes, 200);
      }
      return http.Response('not found', 404);
    });

    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      clientProvider: (_) async => client,
      executor: (command) async {
        commands.add(command);
        if (command.executable == uvTarget.path &&
            command.arguments.length == 1 &&
            command.arguments.single == '--version') {
          return ProcessResult(1, 0, 'uv 0.9.20 (abc 2026-01-01)\n', '');
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(uvTarget.readAsBytesSync(), newUvBytes);
    expect(
      requests.any(
        (uri) =>
            uri.host == 'api.github.com' &&
            uri.path.endsWith('/repos/astral-sh/uv/releases/latest'),
      ),
      isTrue,
    );
    expect(requests.any((uri) => uri.host == 'github.com'), isTrue);
    final pipInstall = commands.lastWhere(
      (command) =>
          command.arguments.length >= 3 &&
          command.arguments[0] == 'pip' &&
          command.arguments[1] == 'install',
    );
    expect(pipInstall.executable, uvTarget.path);
    expect(pipInstall.arguments.last, endsWith('[extend]'));
    expect(
      uvTarget.parent.listSync().map((entity) => p.basename(entity.path)),
      ['uv'],
    );

    final downloadCountBefore = requests
        .where((uri) => uri.host == 'github.com')
        .length;
    final packageCommands = <ProcessCommand>[];
    final packageRuntime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      clientProvider: (_) async => client,
      executor: (command) async {
        packageCommands.add(command);
        if (command.executable == uvTarget.path &&
            command.arguments.length == 1 &&
            command.arguments.single == '--version') {
          return ProcessResult(1, 0, 'uv 0.9.30 (def 2026-02-01)\n', '');
        }
        if (command.arguments.length >= 2 && command.arguments[1] == 'list') {
          return ProcessResult(1, 0, '[]', '');
        }
        return ProcessResult(1, 0, '', '');
      },
    );
    await packageRuntime.listPackages(paths: paths, directories: directories);
    expect(
      requests.where((uri) => uri.host == 'github.com').length,
      downloadCountBefore,
    );
    expect(
      packageCommands.any(
        (command) =>
            command.arguments.length >= 2 &&
            command.arguments[0] == 'pip' &&
            command.arguments[1] == 'list',
      ),
      isTrue,
    );
  });

  test('uv 检查或下载失败时继续使用本地版本', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-uv-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(p.join(paths.config.sourceDir, 'pyproject.toml'))
        .writeAsString('''
[project]
name = "olivos"
dependencies = ["Flask"]

[project.optional-dependencies]
extend = []
''');
    await File(venvPython).create(recursive: true);
    final uvTarget = File(p.join(directories.runtimes.path, 'uv', 'uv'));
    await uvTarget.parent.create(recursive: true);
    final originalBytes = [1, 2, 3];
    await uvTarget.writeAsBytes(originalBytes);

    final requests = <Uri>[];
    var mode = 0;
    final client = MockClient((request) async {
      requests.add(request.url);
      if (request.url.host == 'api.github.com' &&
          request.url.path.endsWith('/repos/astral-sh/uv/releases/latest')) {
        if (mode == 0) return http.Response('server error', 500);
        return http.Response(
          jsonEncode({
            'tag_name': '0.9.30',
            'assets': [
              {
                'name': 'uv-x86_64-unknown-linux-gnu.tar.gz',
                'browser_download_url': 'https://github.com/astral-sh/uv/releases/download/0.9.30/uv-x86_64-unknown-linux-gnu.tar.gz',
              },
            ],
          }),
          200,
        );
      }
      if (request.url.host == 'github.com') {
        return http.Response('download failed', 500);
      }
      return http.Response('not found', 404);
    });

    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      clientProvider: (_) async => client,
      executor: (command) async {
        commands.add(command);
        if (command.executable == uvTarget.path &&
            command.arguments.length == 1 &&
            command.arguments.single == '--version') {
          return ProcessResult(1, 0, 'uv 0.9.20 (abc 2026-01-01)\n', '');
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );
    expect(uvTarget.readAsBytesSync(), originalBytes);
    expect(requests.any((uri) => uri.host == 'github.com'), isFalse);
    expect(commands.last.arguments.last, endsWith('[extend]'));

    mode = 1;
    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
      forceDependencies: true,
    );
    expect(uvTarget.readAsBytesSync(), originalBytes);
    expect(requests.any((uri) => uri.host == 'github.com'), isTrue);
    final pipInstall = commands.lastWhere(
      (command) =>
          command.arguments.length >= 3 &&
          command.arguments[0] == 'pip' &&
          command.arguments[1] == 'install',
    );
    expect(pipInstall.executable, uvTarget.path);
  });

  test('本地无 uv 且查询最新版失败时回退到 latest 下载地址', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-uv-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(p.join(paths.config.sourceDir, 'pyproject.toml'))
        .writeAsString('''
[project]
name = "olivos"
dependencies = ["Flask"]

[project.optional-dependencies]
extend = []
''');
    await File(venvPython).create(recursive: true);

    final newUvBytes = [4, 5, 6];
    final archive = Archive()..add(ArchiveFile.bytes('uv/uv', newUvBytes));
    final gzBytes = GZipEncoder().encodeBytes(
      TarEncoder().encodeBytes(archive),
    );
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      if (request.url.host == 'api.github.com') {
        return http.Response('server error', 500);
      }
      if (request.url.host == 'github.com') {
        return http.Response.bytes(gzBytes, 200);
      }
      return http.Response('not found', 404);
    });
    final uvTarget = File(p.join(directories.runtimes.path, 'uv', 'uv'));

    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      clientProvider: (_) async => client,
      executor: (_) async => ProcessResult(1, 0, '', ''),
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(uvTarget.readAsBytesSync(), newUvBytes);
    expect(
      requests.any(
        (uri) =>
            uri.host == 'github.com' &&
            uri.path.endsWith(
              '/releases/latest/download/uv-x86_64-unknown-linux-gnu.tar.gz',
            ),
      ),
      isTrue,
    );
  });
  List<int> buildZip(Map<String, List<int>> files) {
    final archive = Archive();
    for (final entry in files.entries) {
      archive.add(ArchiveFile.bytes(entry.key, entry.value));
    }
    return ZipEncoder().encodeBytes(archive);
  }

  Map<String, dynamic> buildPypyManifestJson({
    required List<int> runtimeBytes,
    required List<int> compatBytes,
    required List<int> wheelhouseBytes,
    required String platformKey,
    required String topDir,
    required String python,
    required String wheelName,
    required List<int> wheelBytes,
  }) {
    final otherPlatform = platformKey == 'windows-x64'
        ? 'linux-x64'
        : 'windows-x64';
    return {
      'schema': 1,
      'runtime': {
        'family': 'pypy',
        'pypyVersion': '7.3.23',
        'pythonVersion': '3.11.15',
        'abi': 'pp73',
        'download': true,
        'platforms': {
          platformKey: {
            'url': platformKey == 'windows-x64'
                ? 'https://downloads.python.org/pypy/pypy3.11-v7.3.23-win64.zip'
                : 'https://downloads.python.org/pypy/pypy3.10-v7.3.23-linux64.tar.gz',
            'sha256': sha256.convert(runtimeBytes).toString(),
            'size': runtimeBytes.length,
            'archive': platformKey == 'windows-x64' ? 'zip' : 'tar.gz',
            'topDir': topDir,
            'python': python,
          },
          otherPlatform: {
            'url': 'https://example.invalid/$otherPlatform',
            'sha256': 'b' * 64,
            'size': 0,
            'archive': 'zip',
            'topDir': 'unused',
            'python': 'python.exe',
          },
        },
      },
      'wheelhouse': {
        'archive': 'pypy-wheelhouse-1.0.19.zip',
        'url': 'https://github.com/OlivOS-Team/OlivOS-Companion/releases/download/v1.0.19/pypy-wheelhouse-1.0.19.zip',
        'size': wheelhouseBytes.length,
        'sha256': sha256.convert(wheelhouseBytes).toString(),
        'platforms': {
          platformKey: {
            'dir': platformKey,
            'files': [
              {
                'package': 'gevent',
                'version': '26.9.0',
                'file': wheelName,
                'sha256': sha256.convert(wheelBytes).toString(),
              },
            ],
          },
          otherPlatform: {'dir': otherPlatform, 'files': const []},
        },
      },
      'supplements': [
        {'requirement': 'pywebview==6.2.1', 'noDeps': true},
        {'requirement': 'bottle==0.13.5'},
        {'requirement': 'json5==0.17.3'},
      ],
      'compat': {
        'asset': 'assets/pypy/compat.zip',
        'sha256': sha256.convert(compatBytes).toString(),
      },
      'env': {'PYYAML_FORCE_LIBYAML': '0'},
    };
  }

  test('托管 PyPy 下载运行时与依赖包、创建 venv、安装垫片并记录标记', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-pypy-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final sourceDir = p.join(temp.path, 'sources', '1.0.8');
    await Directory(sourceDir).create(recursive: true);
    await File(p.join(sourceDir, 'pyproject.toml')).writeAsString('''
[project]
name = "olivos"
dependencies = [
    "Flask",
    "pywin32; sys_platform == 'win32' and platform_python_implementation != 'PyPy'",
    "pywin32-ctypes; sys_platform == 'win32' and platform_python_implementation == 'PyPy'",
]

[project.optional-dependencies]
extend = ["lxml"]
''');
    final paths = LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: sourceDir,
        instanceDir: p.join(temp.path, 'instances', 'local-1'),
        port: 20480,
        python: 'pypy:7.3.23',
      ),
    );
    final venvPython = paths.pythonExecutable(isWindows: true);
    final runtimeBytes = buildZip({
      'pypy3.11-v7.3.23-win64/python.exe': [1, 2, 3],
    });
    final compatBytes = buildZip({
      'pyjson5.py': utf8.encode('shim'),
      'win32com/client.py': utf8.encode('compat'),
    });
    const wheelName = 'gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl';
    final wheelBytes = [4, 5, 6];
    final wheelhouseBytes = buildZip({'windows-x64/$wheelName': wheelBytes});
    final manifest = PypyManifest.fromJson(
      buildPypyManifestJson(
        runtimeBytes: runtimeBytes,
        compatBytes: compatBytes,
        wheelhouseBytes: wheelhouseBytes,
        platformKey: 'windows-x64',
        topDir: 'pypy3.11-v7.3.23-win64',
        python: 'python.exe',
        wheelName: wheelName,
        wheelBytes: wheelBytes,
      ),
    );
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      if (request.url.host == 'downloads.python.org') {
        return http.Response.bytes(runtimeBytes, 200);
      }
      if (request.url.host == 'github.com') {
        return http.Response.bytes(wheelhouseBytes, 200);
      }
      return http.Response('not found', 404);
    });
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
      uvExecutableOverride: '/fake/uv',
      clientProvider: (_) async => client,
      pypyManifestLoader: () async => manifest,
      pypyAssetLoader: (_) async => compatBytes,
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'venv') {
          await File(venvPython).parent.create(recursive: true);
          await File(venvPython).create(recursive: true);
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    final runtimeExe = p.join(
      directories.runtimes.path,
      'pypy',
      'pypy-7.3.23-windows-x64',
      'python.exe',
    );
    expect(File(runtimeExe).existsSync(), isTrue);
    final compatDir = p.join(
      directories.runtimes.path,
      'pypy-compat',
      sha256.convert(compatBytes).toString(),
    );
    expect(File(p.join(compatDir, 'pyjson5.py')).existsSync(), isTrue);
    expect(
      File(p.join(compatDir, 'win32com', 'client.py')).existsSync(),
      isTrue,
    );
    expect(requests.map((uri) => uri.host).toList(), [
      'downloads.python.org',
      'github.com',
    ]);
    final uvCommands = commands
        .where((command) => command.executable == '/fake/uv')
        .toList();
    expect(uvCommands, hasLength(5));
    expect(uvCommands[0].arguments, [
      'venv',
      '--python',
      runtimeExe,
      paths.venvDirectory,
    ]);
    final installArgs = uvCommands[1].arguments;
    expect(installArgs.take(5), [
      'pip',
      'install',
      '--python',
      venvPython,
      '--find-links',
    ]);
    final wheelhouseDir = installArgs[5];
    expect(File(p.join(wheelhouseDir, wheelName)).existsSync(), isTrue);
    expect(installArgs.last, endsWith('[extend]'));
    expect(uvCommands[1].environment?['PYYAML_FORCE_LIBYAML'], '0');
    expect(
      uvCommands[2].arguments,
      containsAllInOrder(['--no-deps', 'pywebview==6.2.1']),
    );
    expect(
      uvCommands.any((command) => command.arguments.contains('bottle==0.13.5')),
      isTrue,
    );
    expect(
      uvCommands.any((command) => command.arguments.contains('json5==0.17.3')),
      isTrue,
    );
    final marker = jsonDecode(
      await File(p.join(paths.venvDirectory, '.deps.json')).readAsString(),
    ) as Map;
    expect(marker['implementation'], 'PyPy');
    expect(marker['pythonVersion'], '3.11.15');
    expect(marker['pythonSelection'], 'pypy:7.3.23');
    expect(marker['manifestVersion'], '7.3.23-3.11.15-pp73');
    expect(marker['compatHash'], sha256.convert(compatBytes).toString());
    expect(
      marker['wheelhouseArchiveHash'],
      sha256.convert(wheelhouseBytes).toString(),
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );
    expect(requests, hasLength(2));
    expect(
      commands.where((command) => command.executable == '/fake/uv'),
      hasLength(5),
    );
  });

  test('系统 PyPy 通过已有 venv 的 pyvenv.cfg 识别并按 PyPy 流程安装依赖', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-sys-pypy-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final sourceDir = p.join(temp.path, 'sources', '1.0.8');
    await Directory(sourceDir).create(recursive: true);
    await File(p.join(sourceDir, 'pyproject.toml')).writeAsString('test');
    final paths = LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: sourceDir,
        instanceDir: p.join(temp.path, 'instances', 'local-1'),
        port: 20480,
        python: '/opt/pypy3/bin/python3',
      ),
    );
    final venvPython = paths.pythonExecutable(isWindows: false);
    await File(venvPython).parent.create(recursive: true);
    await File(venvPython).create(recursive: true);
    await File(p.join(paths.venvDirectory, 'pyvenv.cfg'))
        .writeAsString('home = /opt/pypy3\nimplementation = PyPy\n');
    final compatBytes = buildZip({'pyjson5.py': utf8.encode('shim')});
    const wheelName =
        'gevent-26.9.0-pp311-pypy311_pp73-manylinux_2_28_x86_64.whl';
    final wheelBytes = [7, 8, 9];
    final wheelhouseBytes = buildZip({'linux-x64/$wheelName': wheelBytes});
    final manifest = PypyManifest.fromJson(
      buildPypyManifestJson(
        runtimeBytes: [1],
        compatBytes: compatBytes,
        wheelhouseBytes: wheelhouseBytes,
        platformKey: 'linux-x64',
        topDir: 'pypy3.11-v7.3.23-linux64',
        python: 'bin/python3',
        wheelName: wheelName,
        wheelBytes: wheelBytes,
      ),
    );
    final requests = <Uri>[];
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      clientProvider: (_) async => MockClient((request) async {
        requests.add(request.url);
        if (request.url.host == 'github.com') {
          return http.Response.bytes(wheelhouseBytes, 200);
        }
        return http.Response('not found', 404);
      }),
      pypyManifestLoader: () async => manifest,
      pypyAssetLoader: (_) async => compatBytes,
      executor: (command) async {
        commands.add(command);
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(requests.map((uri) => uri.host).toList(), ['github.com']);
    final uvCommands = commands
        .where((command) => command.executable == '/fake/uv')
        .toList();
    expect(uvCommands, hasLength(4));
    expect(uvCommands.first.arguments.take(5), [
      'pip',
      'install',
      '--python',
      venvPython,
      '--find-links',
    ]);
    expect(uvCommands.first.environment?['PYYAML_FORCE_LIBYAML'], '0');
    final marker = jsonDecode(
      await File(p.join(paths.venvDirectory, '.deps.json')).readAsString(),
    ) as Map;
    expect(marker['implementation'], 'PyPy');
    expect(marker['pythonSelection'], '/opt/pypy3/bin/python3');
    final compatDir = p.join(
      directories.runtimes.path,
      'pypy-compat',
      sha256.convert(compatBytes).toString(),
    );
    expect(File(p.join(compatDir, 'pyjson5.py')).existsSync(), isTrue);
  });

  test('切换托管 CPython 版本时删除并重建不匹配的 venv', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-venv-switch-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp, python: 'managed:3.11');
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(p.join(paths.config.sourceDir, 'pyproject.toml'))
        .writeAsString('test');
    final concretePython = File(
      p.join(
        directories.runtimes.path,
        'python',
        'python-3.11.18',
        'bin',
        'python3',
      ),
    );
    await concretePython.parent.create(recursive: true);
    await concretePython.create(recursive: true);
    // 遗留的 3.15.3 venv（home 被改到 3.11.18 但 version_info 仍是 3.15.3）。
    await File(venvPython).create(recursive: true);
    await File(p.join(paths.venvDirectory, 'stale.txt')).writeAsString('old');
    final venvConfig = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
    await venvConfig.writeAsString(
      'home = ${p.join(directories.runtimes.path, 'python', 'python-3.15.3')}\n'
      'implementation = CPython\n'
      'version_info = 3.15.3\n'
      'python-version = 3.15\n'
      'include-system-site-packages = false\n',
    );
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'venv') {
          await Directory(venvPython).parent.create(recursive: true);
          await File(venvPython).create(recursive: true);
          await venvConfig.writeAsString(
            'home = ${p.dirname(concretePython.path)}\n'
            'implementation = CPython\n'
            'version_info = 3.11.18\n'
            'python-version = 3.11\n'
            'include-system-site-packages = false\n',
          );
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(commands.first.arguments, [
      'venv',
      '--python',
      concretePython.path,
      paths.venvDirectory,
    ]);
    expect(
      File(p.join(paths.venvDirectory, 'stale.txt')).existsSync(),
      isFalse,
    );
    expect(await venvConfig.readAsString(), contains('version_info = 3.11.18'));
    expect(commands.last.arguments.first, 'pip');
    final marker = jsonDecode(
      await File(p.join(paths.venvDirectory, '.deps.json')).readAsString(),
    ) as Map;
    expect(marker['implementation'], 'CPython');
    expect(marker['pythonSelection'], 'managed:3.11');

    final commandCount = commands.length;
    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );
    expect(commands.length, commandCount);
  });

  test('已有 venv 来自 PyPy 而目标为托管 CPython 时重建', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-venv-pypy-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp, python: 'managed:3.11');
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(p.join(paths.config.sourceDir, 'pyproject.toml'))
        .writeAsString('test');
    final concretePython = File(
      p.join(
        directories.runtimes.path,
        'python',
        'python-3.11.18',
        'bin',
        'python3',
      ),
    );
    await concretePython.parent.create(recursive: true);
    await concretePython.create(recursive: true);
    await File(venvPython).create(recursive: true);
    final venvConfig = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
    await venvConfig.writeAsString(
      'home = ${p.join(directories.runtimes.path, 'pypy', 'pypy-7.3.23')}\n'
      'implementation = PyPy\n'
      'version_info = 3.11.15\n'
      'python-version = 3.11\n',
    );
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'venv') {
          await Directory(venvPython).parent.create(recursive: true);
          await File(venvPython).create(recursive: true);
          await venvConfig.writeAsString(
            'home = ${p.dirname(concretePython.path)}\n'
            'implementation = CPython\n'
            'version_info = 3.11.18\n'
            'python-version = 3.11\n',
          );
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(commands.first.arguments, [
      'venv',
      '--python',
      concretePython.path,
      paths.venvDirectory,
    ]);
    expect(
      await venvConfig.readAsString(),
      contains('implementation = CPython'),
    );
  });

  test('从托管 Python 切换到系统 Python 时重建 venv', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-venv-system-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp, python: '/usr/bin/python3.11');
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    await File(p.join(paths.config.sourceDir, 'pyproject.toml'))
        .writeAsString('test');
    await File(venvPython).create(recursive: true);
    final venvConfig = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
    await venvConfig.writeAsString(
      'home = ${p.join(directories.runtimes.path, 'python', 'python-3.11.18')}\n'
      'implementation = CPython\n'
      'version_info = 3.11.18\n'
      'python-version = 3.11\n',
    );
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'venv') {
          await Directory(venvPython).parent.create(recursive: true);
          await File(venvPython).create(recursive: true);
          await venvConfig.writeAsString(
            'home = /usr/bin\n'
            'implementation = CPython\n'
            'version_info = 3.11.18\n'
            'python-version = 3.11\n',
          );
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    expect(commands.first.arguments, [
      'venv',
      '--python',
      '/usr/bin/python3.11',
      paths.venvDirectory,
    ]);
    expect(await venvConfig.readAsString(), contains('home = /usr/bin\n'));
  });

  test('选择托管 PyPy 而已有 venv 来自 CPython 时重建', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-venv-topy-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final sourceDir = p.join(temp.path, 'sources', '1.0.8');
    await Directory(sourceDir).create(recursive: true);
    await File(p.join(sourceDir, 'pyproject.toml')).writeAsString('test');
    final paths = LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: sourceDir,
        instanceDir: p.join(temp.path, 'instances', 'local-1'),
        port: 20480,
        python: 'pypy:7.3.23',
      ),
    );
    final venvPython = paths.pythonExecutable(isWindows: true);
    await File(venvPython).parent.create(recursive: true);
    await File(venvPython).create(recursive: true);
    final venvConfig = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
    await venvConfig.writeAsString(
      'home = C:\\Python311\n'
      'implementation = CPython\n'
      'version_info = 3.11.18\n'
      'python-version = 3.11\n',
    );
    final compatBytes = buildZip({'pyjson5.py': utf8.encode('shim')});
    const wheelName = 'gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl';
    final wheelBytes = [7, 8, 9];
    final wheelhouseBytes = buildZip({'windows-x64/$wheelName': wheelBytes});
    final runtimeBytes = buildZip({
      'pypy3.11-v7.3.23-win64/python.exe': [1, 2, 3],
    });
    final manifest = PypyManifest.fromJson(
      buildPypyManifestJson(
        runtimeBytes: runtimeBytes,
        compatBytes: compatBytes,
        wheelhouseBytes: wheelhouseBytes,
        platformKey: 'windows-x64',
        topDir: 'pypy3.11-v7.3.23-win64',
        python: 'python.exe',
        wheelName: wheelName,
        wheelBytes: wheelBytes,
      ),
    );
    final requests = <Uri>[];
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
      uvExecutableOverride: '/fake/uv',
      clientProvider: (_) async => MockClient((request) async {
        requests.add(request.url);
        if (request.url.host == 'downloads.python.org') {
          return http.Response.bytes(runtimeBytes, 200);
        }
        if (request.url.host == 'github.com') {
          return http.Response.bytes(wheelhouseBytes, 200);
        }
        return http.Response('not found', 404);
      }),
      pypyManifestLoader: () async => manifest,
      pypyAssetLoader: (_) async => compatBytes,
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'venv') {
          await Directory(venvPython).parent.create(recursive: true);
          await File(venvPython).create(recursive: true);
          await venvConfig.writeAsString(
            'home = ${p.join(directories.runtimes.path, 'pypy', 'pypy-7.3.23-windows-x64')}\n'
            'implementation = PyPy\n'
            'version_info = 3.11.15\n'
            'python-version = 3.11\n',
          );
        }
        return ProcessResult(1, 0, '', '');
      },
    );

    await runtime.prepareEnvironment(
      paths: paths,
      config: paths.config,
      directories: directories,
    );

    final venvCommand = commands.firstWhere(
      (command) => command.arguments.first == 'venv',
    );
    expect(venvCommand.arguments, [
      'venv',
      '--python',
      p.join(
        directories.runtimes.path,
        'pypy',
        'pypy-7.3.23-windows-x64',
        'python.exe',
      ),
      paths.venvDirectory,
    ]);
    expect(await venvConfig.readAsString(), contains('implementation = PyPy'));
    expect(requests.map((uri) => uri.host).toList()..sort(), [
      'downloads.python.org',
      'github.com',
    ]);
  });
}
