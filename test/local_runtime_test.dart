import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/local_runtime.dart';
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

  test('托管 Python 通过 uv 安装解释器并创建 venv', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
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

    expect(commands, hasLength(3));
    expect(commands[0].arguments, ['python', 'install', '3.11']);
    expect(commands[1].arguments, [
      'venv',
      '--python',
      '3.11',
      '--python-preference',
      'only-managed',
      paths.venvDirectory,
    ]);
    expect(commands[2].arguments.take(4), [
      'pip',
      'install',
      '--python',
      venvPython,
    ]);
    expect(commands[2].arguments.last, endsWith('[extend]'));
    expect(
      commands[2].arguments.last,
      contains(p.join(directories.cache.path, 'build')),
    );
  });

  test('uv 创建版本链接目录失败但托管 Python 已落盘时回退到具体解释器', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final paths = pathsFor(temp);
    final venvPython = paths.pythonExecutable(isWindows: false);
    await Directory(paths.config.sourceDir).create(recursive: true);
    final concretePython = File(
      p.join(
        directories.runtimes.path,
        'python',
        'cpython-3.11.18-linux-x86_64-gnu',
        'bin',
        'python3',
      ),
    );
    final commands = <ProcessCommand>[];
    final runtime = LocalRuntimeManager(
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
      uvExecutableOverride: '/fake/uv',
      executor: (command) async {
        commands.add(command);
        if (command.arguments.first == 'python') {
          await concretePython.parent.create(recursive: true);
          await concretePython.create(recursive: true);
          return ProcessResult(
            1,
            1,
            '',
            'error: Failed to create Python minor version link directory',
          );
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

    expect(commands[0].arguments, ['python', 'install', '3.11']);
    expect(commands[1].arguments, [
      'venv',
      '--python',
      concretePython.path,
      '--python-preference',
      'only-managed',
      paths.venvDirectory,
    ]);
    expect(commands[2].arguments.first, 'pip');
  });

  test('已存在具体托管 Python 时跳过 uv python install 并复用最高补丁版本', () async {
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
        'cpython-3.11.18-linux-x86_64-gnu',
        'bin',
        'python3',
      ),
    );
    await older.parent.create(recursive: true);
    await older.create(recursive: true);
    await newer.parent.create(recursive: true);
    await newer.create(recursive: true);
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

    expect(commands[0].arguments, [
      'venv',
      '--python',
      newer.path,
      '--python-preference',
      'only-managed',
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
}
