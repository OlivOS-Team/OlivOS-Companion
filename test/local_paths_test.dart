import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/app_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.supportPath);

  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

void main() {
  late PathProviderPlatform originalPathProvider;

  setUp(() {
    originalPathProvider = PathProviderPlatform.instance;
    AppPaths.resetForTesting();
  });

  tearDown(() {
    PathProviderPlatform.instance = originalPathProvider;
    AppPaths.resetForTesting();
  });

  Future<Directory> initializeWindows(String root) async {
    final installDir = p.join(root, 'install');
    await Directory(installDir).create(recursive: true);
    await AppPaths.initialize(
      environment: AppPathsEnvironment(
        isWindows: true,
        resolvedExecutable: p.join(installDir, 'olivos_companion.exe'),
        environment: const {},
        pathProvider: _FakePathProvider(p.join(root, 'support')),
      ),
    );
    return Directory(installDir);
  }

  test('默认目录在安装目录的 userdata/olivos 下', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-local-paths-');
    addTearDown(() => temp.delete(recursive: true));
    final installDir = await initializeWindows(temp.path);

    final directories = await LocalDirectories.resolve(
      const LocalStorageSettings(),
    );

    final root = p.join(installDir.path, 'userdata', 'olivos');
    expect(directories.root.path, root);
    expect(directories.sources.path, p.join(root, 'sources'));
    expect(directories.instances.path, p.join(root, 'instances'));
    expect(directories.runtimes.path, p.join(root, 'runtimes'));
    expect(directories.cache.path, p.join(root, 'cache'));
    expect(
      directories.instanceDirectory('abc').path,
      p.join(root, 'instances', 'abc'),
    );
  });

  test('用户覆盖的目录分别生效，未覆盖项保持默认', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-local-paths-');
    addTearDown(() => temp.delete(recursive: true));
    final installDir = await initializeWindows(temp.path);
    final root = p.join(installDir.path, 'userdata', 'olivos');

    final directories = await LocalDirectories.resolve(
      const LocalStorageSettings(
        sourcesDir: r'D:\OlivOS\sources',
        instancesDir: r'E:\OlivOS\instances',
      ),
    );

    expect(directories.root.path, root);
    expect(directories.sources.path, r'D:\OlivOS\sources');
    expect(directories.instances.path, r'E:\OlivOS\instances');
    expect(directories.runtimes.path, p.join(root, 'runtimes'));
    expect(directories.cache.path, p.join(root, 'cache'));
  });

  test('非 Windows 平台默认目录在应用支持目录下', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-local-paths-');
    addTearDown(() => temp.delete(recursive: true));
    final support = p.join(temp.path, 'support');

    await AppPaths.initialize(
      environment: AppPathsEnvironment(
        isWindows: false,
        resolvedExecutable: p.join(temp.path, 'olivos_companion'),
        environment: const {},
        pathProvider: _FakePathProvider(support),
      ),
    );

    final directories = await LocalDirectories.resolve(
      const LocalStorageSettings(),
    );

    final root = p.join(support, 'olivos');
    expect(directories.root.path, root);
    expect(directories.sources.path, p.join(root, 'sources'));
    expect(directories.instances.path, p.join(root, 'instances'));
  });
}
