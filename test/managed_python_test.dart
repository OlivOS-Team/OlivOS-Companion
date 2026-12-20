import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/managed_python.dart';
import 'package:path/path.dart' as p;

void main() {
  test('平台映射到 python-build-standalone 目标三元组', () {
    expect(
      pythonPlatformTriple(
        isWindows: true,
        isMacOS: false,
        abi: Abi.windowsX64,
      ),
      'x86_64-pc-windows-msvc',
    );
    expect(
      pythonPlatformTriple(
        isWindows: true,
        isMacOS: false,
        abi: Abi.windowsArm64,
      ),
      'aarch64-pc-windows-msvc',
    );
    expect(
      pythonPlatformTriple(
        isWindows: false,
        isMacOS: true,
        abi: Abi.macosArm64,
      ),
      'aarch64-apple-darwin',
    );
    expect(
      pythonPlatformTriple(isWindows: false, isMacOS: false, abi: Abi.linuxX64),
      'x86_64-unknown-linux-gnu',
    );
    expect(
      () => pythonPlatformTriple(
        isWindows: false,
        isMacOS: false,
        abi: Abi.androidArm64,
      ),
      throwsA(isA<ManagedPythonException>()),
    );
  });

  test('选择最高补丁版本且只匹配目标平台与 stripped 归档', () {
    final release = <String, dynamic>{
      'tag_name': '20261215',
      'assets': [
        {
          'name': 'cpython-3.11.17+20261215-x86_64-pc-windows-msvc-install_only_stripped.tar.gz',
          'browser_download_url': 'https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.11.17%2B20261215-x86_64-pc-windows-msvc-install_only_stripped.tar.gz',
          'digest': 'sha256:aaaa',
        },
        {
          'name': 'cpython-3.11.18+20261215-x86_64-pc-windows-msvc-install_only_stripped.tar.gz',
          'browser_download_url': 'https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.11.18%2B20261215-x86_64-pc-windows-msvc-install_only_stripped.tar.gz',
          'digest': 'sha256:BBBB',
        },
        {
          'name': 'cpython-3.11.19+20261215-x86_64-pc-windows-msvc-install_only.tar.gz',
          'browser_download_url': 'https://example.invalid/unstripped',
        },
        {
          'name': 'cpython-3.11.20+20261215-aarch64-pc-windows-msvc-install_only_stripped.tar.gz',
          'browser_download_url': 'https://example.invalid/arm64',
        },
        {
          'name': 'cpython-3.12.10+20261215-x86_64-pc-windows-msvc-install_only_stripped.tar.gz',
          'browser_download_url': 'https://example.invalid/other-version',
        },
      ],
    };
    final asset = selectManagedPythonAsset(
      release: release,
      version: '3.11',
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
    );
    expect(asset, isNotNull);
    expect(asset!.version, '3.11.18');
    expect(asset.patch, 18);
    expect(asset.sha256Digest, 'bbbb');
    expect(asset.directoryName, 'python-3.11.18');
    expect(asset.url.host, 'github.com');

    final exact = selectManagedPythonAsset(
      release: release,
      version: '3.11.17',
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
    );
    expect(exact?.version, '3.11.17');

    expect(
      selectManagedPythonAsset(
        release: release,
        version: '3.13',
        isWindows: true,
        isMacOS: false,
        abi: Abi.windowsX64,
      ),
      isNull,
    );
  });

  test('解压 python-build-standalone 归档时去除顶层 python 目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-python-');
    addTearDown(() => temp.delete(recursive: true));
    final archive = Archive()
      ..add(ArchiveFile.string('python/pyvenv.cfg', 'home = /x\n'))
      ..add(ArchiveFile.bytes('python/bin/python3', [7, 8, 9]));
    final gzBytes = GZipEncoder().encodeBytes(
      TarEncoder().encodeBytes(archive),
    );
    await extractManagedPythonArchive(
      archiveBytes: gzBytes,
      targetDirectory: temp,
      isWindows: false,
    );
    expect(await File(p.join(temp.path, 'bin', 'python3')).readAsBytes(), [
      7,
      8,
      9,
    ]);
    expect(
      await File(p.join(temp.path, 'pyvenv.cfg')).readAsString(),
      'home = /x\n',
    );
  });
}
