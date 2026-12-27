import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/pypy_runtime.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;

List<int> zipBytes(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Map<String, dynamic> manifestJson({
  required List<int> compatZip,
  required List<int> wheelhouseZip,
  Map<String, List<int>> wheelFiles = const {},
}) {
  final wheelHash = sha256.convert(wheelhouseZip).toString();
  final files = wheelFiles.entries
      .map(
        (entry) => {
          'package': entry.key.split('-').first,
          'version': entry.key.split('-')[1],
          'file': entry.key,
          'sha256': sha256.convert(entry.value).toString(),
        },
      )
      .toList();
  return {
    'schema': 1,
    'runtime': {
      'family': 'pypy',
      'pypyVersion': '7.3.23',
      'pythonVersion': '3.11.15',
      'abi': 'pp73',
      'download': true,
      'platforms': {
        'windows-x64': {
          'url': 'https://downloads.python.org/pypy/test-win.zip',
          'sha256': 'a' * 64,
          'size': 0,
          'archive': 'zip',
          'topDir': 'pypy-win',
          'python': 'python.exe',
        },
        'linux-x64': {
          'url': 'https://downloads.python.org/pypy/test-linux.tar.gz',
          'sha256': 'b' * 64,
          'size': 0,
          'archive': 'tar.gz',
          'topDir': 'pypy-linux',
          'python': 'bin/python3',
        },
      },
    },
    'wheelhouse': {
      'archive': 'pypy-wheelhouse-1.0.20.zip',
      'url': 'https://github.com/OlivOS-Team/OlivOS-Companion/releases/download/v1.0.20/pypy-wheelhouse-1.0.20.zip',
      'size': wheelhouseZip.length,
      'sha256': wheelHash,
      'platforms': {
        'windows-x64': {'dir': 'windows-x64', 'files': files},
        'linux-x64': {'dir': 'linux-x64', 'files': const []},
      },
    },
    'supplements': [
      {'requirement': 'pywebview==6.2.1', 'noDeps': true},
    ],
    'compat': {
      'asset': 'assets/pypy/compat.zip',
      'sha256': sha256.convert(compatZip).toString(),
    },
    'env': {'PYYAML_FORCE_LIBYAML': '0'},
  };
}

LocalDirectories directoriesAt(Directory root) {
  return LocalDirectories(
    root: root,
    sources: Directory(p.join(root.path, 'sources')),
    instances: Directory(p.join(root.path, 'instances')),
    runtimes: Directory(p.join(root.path, 'runtimes')),
    cache: Directory(p.join(root.path, 'cache')),
  );
}

void main() {
  test('平台映射只支持 Windows x64 与 Linux x64', () {
    expect(
      pypyPlatformKey(isWindows: true, isMacOS: false, abi: Abi.windowsX64),
      'windows-x64',
    );
    expect(
      pypyPlatformKey(isWindows: false, isMacOS: false, abi: Abi.linuxX64),
      'linux-x64',
    );
    expect(
      () =>
          pypyPlatformKey(isWindows: false, isMacOS: true, abi: Abi.macosArm64),
      throwsA(isA<PypyAssetException>()),
    );
    expect(
      () => pypyPlatformKey(
        isWindows: false,
        isMacOS: false,
        abi: Abi.linuxArm64,
      ),
      throwsA(isA<PypyAssetException>()),
    );
  });

  test('manifest 解析与版本标签', () {
    final compat = zipBytes({'pyjson5.py': utf8.encode('x')});
    final wheel = zipBytes({
      'windows-x64/gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl': [1, 2, 3],
    });
    final manifest = PypyManifest.fromJson(
      manifestJson(
        compatZip: compat,
        wheelhouseZip: wheel,
        wheelFiles: {
          'gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl': [1, 2, 3],
        },
      ),
    );
    expect(manifest.pypyVersion, '7.3.23');
    expect(manifest.pythonVersion, '3.11.15');
    expect(manifest.abi, 'pp73');
    expect(manifest.versionLabel, '7.3.23-3.11.15-pp73');
    expect(manifest.runtimePlatformFor('windows-x64').python, 'python.exe');
    expect(manifest.wheelhousePlatformFor('windows-x64').files, hasLength(1));
    expect(
      manifest.wheelhousePlatformFor('windows-x64').files.single.package,
      'gevent',
    );
    expect(
      () => PypyManifest.fromJson({'schema': 1}),
      throwsA(isA<PypyAssetException>()),
    );
  });

  test('解压 PyPy 运行时 zip/tar.gz 时剥离顶层目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-pypy-');
    addTearDown(() => temp.delete(recursive: true));
    final zip = zipBytes({
      'pypy-win/python.exe': [1, 2, 3],
      'pypy-win/Lib/readme.txt': utf8.encode('ok'),
    });
    final zipTarget = Directory(p.join(temp.path, 'zip'));
    await extractPypyArchive(
      archiveBytes: zip,
      archiveName: 'pypy-win.zip',
      topDir: 'pypy-win',
      targetDirectory: zipTarget,
      isWindows: true,
    );
    expect(await File(p.join(zipTarget.path, 'python.exe')).readAsBytes(), [
      1,
      2,
      3,
    ]);
    expect(
      await File(p.join(zipTarget.path, 'Lib', 'readme.txt')).readAsString(),
      'ok',
    );

    final archive = Archive()
      ..add(ArchiveFile.bytes('pypy-linux/bin/python3', [4, 5, 6]))
      ..add(ArchiveFile.string('pypy-linux/pyvenv.cfg', 'home = /x\n'));
    final tar = GZipEncoder().encodeBytes(TarEncoder().encodeBytes(archive));
    final tarTarget = Directory(p.join(temp.path, 'tar'));
    await extractPypyArchive(
      archiveBytes: tar,
      archiveName: 'pypy-linux.tar.gz',
      topDir: 'pypy-linux',
      targetDirectory: tarTarget,
      isWindows: false,
    );
    expect(await File(p.join(tarTarget.path, 'bin', 'python3')).readAsBytes(), [
      4,
      5,
      6,
    ]);
  });

  test('解压 wheelhouse 只取当前平台并校验文件哈希', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-wheelhouse-');
    addTearDown(() => temp.delete(recursive: true));
    final wheelBytes = [7, 8, 9];
    final zip = zipBytes({
      'windows-x64/gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl': wheelBytes,
      'linux-x64/gevent-26.9.0-pp311-pypy311_pp73-manylinux_2_28_x86_64.whl': [
        1,
      ],
    });
    final manifest = PypyManifest.fromJson(
      manifestJson(
        compatZip: zipBytes({
          'pyjson5.py': [1],
        }),
        wheelhouseZip: zip,
        wheelFiles: {
          'gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl': wheelBytes,
        },
      ),
    );
    final target = Directory(p.join(temp.path, 'win'));
    await extractPypyWheelhouse(
      archiveBytes: zip,
      platform: manifest.wheelhousePlatformFor('windows-x64'),
      targetDirectory: target,
    );
    expect(
      await File(
        p.join(target.path, 'gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl'),
      ).readAsBytes(),
      wheelBytes,
    );
    expect(
      File(
        p.join(
          target.path,
          'gevent-26.9.0-pp311-pypy311_pp73-manylinux_2_28_x86_64.whl',
        ),
      ).existsSync(),
      isFalse,
    );

    final badManifest = PypyManifest.fromJson({
      ...manifestJson(
        compatZip: zipBytes({
          'pyjson5.py': [1],
        }),
        wheelhouseZip: zip,
        wheelFiles: {
          'gevent-26.9.0-pp311-pypy311_pp73-win_amd64.whl': [9, 9, 9],
        },
      ),
    });
    await expectLater(
      extractPypyWheelhouse(
        archiveBytes: zip,
        platform: badManifest.wheelhousePlatformFor('windows-x64'),
        targetDirectory: Directory(p.join(temp.path, 'bad')),
      ),
      throwsA(isA<PypyAssetException>()),
    );
  });

  test('兼容垫片解压校验哈希并复用缓存', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-compat-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = directoriesAt(temp);
    final compat = zipBytes({
      'pyjson5.py': utf8.encode('shim'),
      'win32com/client.py': utf8.encode('client'),
    });
    final manifest = PypyManifest.fromJson(
      manifestJson(
        compatZip: compat,
        wheelhouseZip: zipBytes({
          'x': [1],
        }),
        wheelFiles: const {},
      ),
    );
    var loads = 0;
    final first = await ensurePypyCompatExtracted(
      directories: directories,
      manifest: manifest,
      assetLoader: (asset) async {
        loads++;
        expect(asset, manifest.compat.asset);
        return compat;
      },
    );
    expect(loads, 1);
    expect(await File(p.join(first, 'pyjson5.py')).readAsString(), 'shim');
    expect(await File(p.join(first, 'win32com', 'client.py')).exists(), isTrue);
    final second = await ensurePypyCompatExtracted(
      directories: directories,
      manifest: manifest,
      assetLoader: (_) async {
        loads++;
        return compat;
      },
    );
    expect(second, first);
    expect(loads, 1);

    final bad = PypyManifest.fromJson({
      ...manifestJson(
        compatZip: compat,
        wheelhouseZip: zipBytes({
          'x': [1],
        }),
        wheelFiles: const {},
      ),
      'compat': {'asset': 'assets/pypy/compat.zip', 'sha256': 'f' * 64},
    });
    await expectLater(
      ensurePypyCompatExtracted(
        directories: directories,
        manifest: bad,
        assetLoader: (_) async => compat,
      ),
      throwsA(isA<PypyAssetException>()),
    );
  });

  test('判定实例 venv 是否为 PyPy', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-pypy-venv-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: '/src',
        instanceDir: temp.path,
        port: 20480,
      ),
    );
    final venvDir = Directory(paths.venvDirectory);
    await venvDir.create(recursive: true);
    final cfg = File(p.join(venvDir.path, 'pyvenv.cfg'));
    await cfg.writeAsString('home = /pypy\nimplementation = PyPy\n');
    expect(await venvUsesPypy(paths), isTrue);
    expect(venvUsesPypySync(paths), isTrue);
    await cfg.writeAsString('home = /cpython\nimplementation = CPython\n');
    expect(await venvUsesPypy(paths), isFalse);
    expect(venvUsesPypySync(paths), isFalse);
  });

  testWidgets('内置 manifest 与 compat.zip 资产一致', (tester) async {
    final manifest = await loadBundledPypyManifest();
    expect(manifest.pypyVersion, '7.3.23');
    expect(manifest.pythonVersion, '3.11.15');
    expect(manifest.abi, 'pp73');
    expect(
      manifest.runtimePlatforms.keys,
      containsAll(['windows-x64', 'linux-x64']),
    );
    expect(manifest.wheelhouse.archive, contains('pypy-wheelhouse-'));
    expect(
      manifest.wheelhouse.url.toString(),
      contains('/releases/download/v'),
    );
    expect(manifest.compat.asset, 'assets/pypy/compat.zip');
    final bytes = await loadBundledPypyAssetBytes(manifest.compat.asset);
    expect(sha256.convert(bytes).toString(), manifest.compat.sha256);
  });
}
