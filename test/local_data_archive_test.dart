import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/local_data_archive.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;

const _tag = '1.0.8-beta.10';

InstanceProfile _profile(
  String instanceDir, {
  LocalRuntimeMode mode = LocalRuntimeMode.source,
  String name = '测试实例',
}) {
  return InstanceProfile(
    id: 'local-1',
    name: name,
    baseUrl: 'http://127.0.0.1:20480',
    kind: InstanceKind.local,
    local: LocalInstanceConfig(
      tag: _tag,
      sourceDir: mode == LocalRuntimeMode.source ? '/src' : '',
      instanceDir: instanceDir,
      port: 20480,
      runtimeMode: mode,
      executablePath: mode == LocalRuntimeMode.release
          ? p.join(instanceDir, 'runtime', 'OlivOS')
          : null,
    ),
  );
}

Future<void> _writeFile(String path, String content) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

List<int> _manifestBytes({
  String format = localInstanceArchiveFormat,
  Object? version = localInstanceArchiveVersion,
  Map<String, Object?> extra = const {},
}) {
  return utf8.encode(
    jsonEncode(<String, Object?>{
      'format': format,
      'version': version,
      'createdAt': '2026-12-21T00:00:00Z',
      'instanceName': '测试实例',
      'tag': _tag,
      'runtimeMode': 'source',
      'includedRoots': ['conf', 'plugin', 'data'],
      'excludedPaths': <String>[],
      ...extra,
    }),
  );
}

Future<String> _writeZip(
  Directory dir,
  String name,
  List<ArchiveFile> entries,
) async {
  final path = p.join(dir.path, name);
  final output = OutputFileStream(path);
  final encoder = ZipEncoder();
  encoder.startEncode(output);
  for (final entry in entries) {
    encoder.add(entry);
  }
  encoder.endEncode();
  output.closeSync();
  return path;
}

void main() {
  test('滚动实例导出清单记录 commitSha，旧清单缺少时兼容为空', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-archive-main-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    const commitSha = '0123456789abcdef0123456789abcdef01234567';
    final instanceDir = p.join(temp.path, 'instances', 'main-1');
    await _writeFile(p.join(instanceDir, 'data', 'conf', 'config.json'), '{}');
    final profile = InstanceProfile(
      id: 'main-1',
      name: 'main 实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'main',
        commitSha: commitSha,
        sourceDir: '/sources/main@$commitSha',
        instanceDir: instanceDir,
        port: 20480,
      ),
    );
    final destination = p.join(temp.path, 'out', 'main.zip');
    final archive = const LocalInstanceDataArchive();
    final result = await archive.exportInstanceData(
      profile: profile,
      destinationPath: destination,
    );
    expect(result.manifest.tag, 'main');
    expect(result.manifest.commitSha, commitSha);

    final info = await archive.inspectArchive(archivePath: destination);
    expect(info.manifest.tag, 'main');
    expect(info.manifest.commitSha, commitSha);

    final legacy = LocalInstanceArchiveManifest.fromJson(<String, dynamic>{
      'format': localInstanceArchiveFormat,
      'version': 1,
      'createdAt': '2026-12-21T00:00:00Z',
      'tag': '1.0.8-beta.10',
      'runtimeMode': 'source',
      'includedRoots': ['conf', 'plugin', 'data'],
      'excludedPaths': <String>[],
    });
    expect(legacy.commitSha, isNull);
    expect(legacy.toJson().containsKey('commitSha'), isFalse);
  });

  test('导出仅包含核心运行数据并生成清单，排除了认证与缓存日志', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-archive-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final instanceDir = p.join(temp.path, 'instances', 'local-1');
    final dataDir = p.join(instanceDir, 'data');
    await _writeFile(p.join(dataDir, 'conf', 'basic.json'), '{"a":1}');
    await _writeFile(p.join(dataDir, 'conf', 'config.json'), '{"b":2}');
    await _writeFile(p.join(dataDir, 'conf', 'webui_auth.json'), 'secret');
    await _writeFile(p.join(dataDir, 'conf', 'webui_token.txt'), 'token');
    await _writeFile(p.join(dataDir, 'conf', 'sub', 'extra.json'), '{}');
    await _writeFile(p.join(dataDir, 'conf', 'temp.tmp'), 'tmp');
    await _writeFile(p.join(dataDir, 'plugin', 'app', 'foo.opk'), 'opk');
    await _writeFile(p.join(dataDir, 'plugin', 'conf', 'UserConfAll.db'), 'db');
    await _writeFile(p.join(dataDir, 'plugin', 'data', 'state.json'), '{}');
    await _writeFile(p.join(dataDir, 'plugin', 'cache', 'cache.bin'), 'cache');
    await _writeFile(p.join(dataDir, 'plugin', 'tmp', 'tmp.bin'), 'tmp');
    await _writeFile(p.join(dataDir, 'plugin', 'other', 'other.bin'), 'other');
    await _writeFile(p.join(dataDir, 'data', 'images', 'pic.png'), 'png');
    await _writeFile(p.join(dataDir, 'data', 'files', 'doc.txt'), 'doc');
    await _writeFile(p.join(dataDir, 'data', 'files', 'doc.lock'), 'lock');
    await _writeFile(p.join(dataDir, 'data', 'webui', 'listen.json'), '{}');
    await _writeFile(p.join(dataDir, 'data', 'webui', 'cap.json'), '{}');
    await _writeFile(p.join(dataDir, 'data', 'audios', 'a.mp3'), 'mp3');
    await _writeFile(p.join(dataDir, 'data', 'videos', 'v.mp4'), 'mp4');
    await _writeFile(p.join(dataDir, 'lib', 'adapter.bin'), 'lib');
    await _writeFile(p.join(dataDir, 'logfile', 'run.log'), 'log');
    await _writeFile(p.join(dataDir, '_MEI123', 'tmp.bin'), 'mei');
    await Directory(p.join(dataDir, 'data', 'files', 'empty'))
        .create(recursive: true);

    final destination = p.join(temp.path, 'out', 'export.zip');
    final progress = <(int, int, int, int, String?)>[];
    final archive = const LocalInstanceDataArchive();
    final result = await archive.exportInstanceData(
      profile: _profile(instanceDir, name: '测试实例'),
      destinationPath: destination,
      appVersion: '0.9.0',
      onProgress: (processed, total, bytes, totalBytes, current) {
        progress.add((processed, total, bytes, totalBytes, current));
      },
    );

    expect(result.destinationPath, p.normalize(p.absolute(destination)));
    expect(result.manifest.tag, _tag);
    expect(result.manifest.runtimeMode, LocalRuntimeMode.source);
    expect(result.manifest.instanceName, '测试实例');
    expect(result.manifest.appVersion, '0.9.0');
    expect(File(destination).existsSync(), isTrue);
    expect(
      Directory(p.dirname(destination))
          .listSync()
          .where((e) => p.basename(e.path).contains('.tmp-')),
      isEmpty,
    );
    expect(progress, isNotEmpty);
    expect(progress.last.$3, result.totalBytes);

    final input = InputFileStream(destination);
    final decoded = ZipDecoder().decodeStream(input, verify: true);
    final names = decoded.map((e) => e.name).toList();
    expect(names, contains(localInstanceArchiveManifestName));
    expect(names, contains('conf/basic.json'));
    expect(names, contains('conf/config.json'));
    expect(names, contains('conf/sub/extra.json'));
    expect(names, contains('plugin/app/foo.opk'));
    expect(names, contains('plugin/conf/UserConfAll.db'));
    expect(names, contains('plugin/data/state.json'));
    expect(names, contains('data/images/pic.png'));
    expect(names, contains('data/files/doc.txt'));
    expect(names, contains('data/webui/cap.json'));
    expect(names, contains('data/audios/a.mp3'));
    expect(names, contains('data/videos/v.mp4'));
    expect(names, contains('data/files/empty/'));
    expect(names, isNot(contains('conf/webui_auth.json')));
    expect(names, isNot(contains('conf/webui_token.txt')));
    expect(names, isNot(contains('plugin/cache/cache.bin')));
    expect(names, isNot(contains('plugin/tmp/tmp.bin')));
    expect(names, isNot(contains('plugin/other/other.bin')));
    expect(names, isNot(contains('data/webui/listen.json')));
    expect(names, isNot(contains('lib/adapter.bin')));
    expect(names, isNot(contains('logfile/run.log')));
    expect(names, isNot(contains('_MEI123/tmp.bin')));
    expect(names, isNot(contains('conf/temp.tmp')));
    expect(names, isNot(contains('data/files/doc.lock')));

    final manifestEntry = decoded.files.firstWhere(
      (entry) => entry.name == localInstanceArchiveManifestName,
    );
    final manifestJson =
        jsonDecode(utf8.decode(manifestEntry.content)) as Map<String, dynamic>;
    expect(manifestJson['format'], localInstanceArchiveFormat);
    expect(manifestJson['version'], 1);
    expect(manifestJson['runtimeMode'], 'source');
    expect(manifestJson['includedRoots'], ['conf', 'plugin', 'data']);
    expect(manifestJson['excludedPaths'], isNot(contains('conf/basic.json')));
    expect(manifestJson['excludedPaths'], contains('conf/webui_auth.json'));
    await input.close();

    final info = await archive.inspectArchive(archivePath: destination);
    expect(info.manifest.tag, _tag);
    expect(info.manifest.instanceName, '测试实例');
    expect(info.fileCount, result.fileCount);
    expect(info.totalBytes, result.totalBytes);
    expect(info.files, contains('conf/basic.json'));
    expect(info.files, isNot(contains('conf/webui_auth.json')));
    expect(
      File(p.join(instanceDir, 'data', 'conf', 'basic.json')).existsSync(),
      isTrue,
    );

    final extractDir = p.join(temp.path, 'extract');
    await archive.extractArchiveData(
      archivePath: destination,
      destinationDirectory: extractDir,
    );
    expect(
      await File(p.join(extractDir, 'conf', 'basic.json')).readAsString(),
      '{"a":1}',
    );
    expect(
      await File(p.join(extractDir, 'plugin', 'conf', 'UserConfAll.db'))
          .readAsString(),
      'db',
    );
    expect(
      Directory(p.join(extractDir, 'data', 'files', 'empty')).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(extractDir, localInstanceArchiveManifestName)).existsSync(),
      isFalse,
    );
  });

  test('发布成品实例清单记录 runtimeMode', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-archive-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final instanceDir = p.join(temp.path, 'instances', 'release-1');
    await _writeFile(p.join(instanceDir, 'data', 'conf', 'config.json'), '{}');
    final archive = const LocalInstanceDataArchive();
    final result = await archive.exportInstanceData(
      profile: _profile(instanceDir, mode: LocalRuntimeMode.release),
      destinationPath: p.join(temp.path, 'release.zip'),
    );
    expect(result.manifest.runtimeMode, LocalRuntimeMode.release);
    final info = await archive.inspectArchive(
      archivePath: result.destinationPath,
    );
    expect(info.manifest.runtimeMode, LocalRuntimeMode.release);
  });

  test('导入解包时跳过旧认证与监听文件并支持旧清单默认源码', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-archive-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archivePath = await _writeZip(temp, 'data.zip', [
      ArchiveFile.bytes(
        localInstanceArchiveManifestName,
        _manifestBytes(extra: {'runtimeMode': null}),
      ),
      ArchiveFile.bytes('conf/config.json', utf8.encode('{"ok":true}')),
      ArchiveFile.bytes('conf/basic.json', utf8.encode('{"legacy":true}')),
      ArchiveFile.bytes('conf/webui_auth.json', utf8.encode('old-auth')),
      ArchiveFile.bytes('conf/webui_token.txt', utf8.encode('old-token')),
      ArchiveFile.bytes('data/webui/listen.json', utf8.encode('{}')),
      ArchiveFile.directory('data/files/'),
    ]);
    final archive = const LocalInstanceDataArchive();
    final info = await archive.inspectArchive(archivePath: archivePath);
    expect(info.manifest.runtimeMode, LocalRuntimeMode.source);
    expect(info.fileCount, 2);
    expect(info.skippedCount, 3);
    expect(
      info.files,
      unorderedEquals(['conf/config.json', 'conf/basic.json']),
    );

    final extractDir = p.join(temp.path, 'extract');
    await archive.extractArchiveData(
      archivePath: archivePath,
      destinationDirectory: extractDir,
    );
    expect(
      File(p.join(extractDir, 'conf', 'config.json')).existsSync(),
      isTrue,
    );
    expect(
      await File(p.join(extractDir, 'conf', 'basic.json')).readAsString(),
      '{"legacy":true}',
    );
    expect(
      File(p.join(extractDir, 'conf', 'webui_auth.json')).existsSync(),
      isFalse,
    );
    expect(
      File(p.join(extractDir, 'conf', 'webui_token.txt')).existsSync(),
      isFalse,
    );
    expect(
      File(p.join(extractDir, 'data', 'webui', 'listen.json')).existsSync(),
      isFalse,
    );
    expect(Directory(p.join(extractDir, 'data', 'files')).existsSync(), isTrue);
  });

  test('拒绝路径穿越、绝对路径、重复条目、符号链接与非法顶层目录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-archive-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archive = const LocalInstanceDataArchive();
    final manifest = ArchiveFile.bytes(
      localInstanceArchiveManifestName,
      _manifestBytes(),
    );

    for (final entry in [
      ArchiveFile.bytes('../evil.txt', utf8.encode('x')),
      ArchiveFile.bytes('/etc/evil.txt', utf8.encode('x')),
      ArchiveFile.bytes('conf/../../evil.txt', utf8.encode('x')),
      ArchiveFile.bytes('conf\\..\\evil.txt', utf8.encode('x')),
      ArchiveFile.bytes('other/evil.txt', utf8.encode('x')),
      ArchiveFile.bytes('lib/evil.txt', utf8.encode('x')),
      ArchiveFile.bytes('plugin/cache/evil.txt', utf8.encode('x')),
      ArchiveFile.bytes('plugin/evil.txt', utf8.encode('x')),
      ArchiveFile.symlink('conf/link', '../secret'),
    ]) {
      final archivePath = await _writeZip(
        temp,
        'bad-${entry.name.hashCode}.zip',
        [manifest, entry],
      );
      await expectLater(
        archive.inspectArchive(archivePath: archivePath),
        throwsA(isA<LocalInstanceArchiveException>()),
        reason: entry.name,
      );
    }

    final duplicate = await _writeZip(temp, 'duplicate.zip', [
      manifest,
      ArchiveFile.bytes('conf/a.txt', utf8.encode('1')),
      ArchiveFile.bytes('conf/a.txt', utf8.encode('2')),
    ]);
    await expectLater(
      archive.inspectArchive(archivePath: duplicate),
      throwsA(isA<LocalInstanceArchiveException>()),
    );

    final duplicateDirFile = await _writeZip(temp, 'duplicate-dir.zip', [
      manifest,
      ArchiveFile.directory('conf/a/'),
      ArchiveFile.bytes('conf/a', utf8.encode('1')),
    ]);
    await expectLater(
      archive.inspectArchive(archivePath: duplicateDirFile),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
  });

  test('拒绝缺失清单、错误格式、不支持的版本与损坏文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-archive-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archive = const LocalInstanceDataArchive();
    await expectLater(
      archive.inspectArchive(
        archivePath: await _writeZip(temp, 'missing.zip', [
          ArchiveFile.bytes('conf/config.json', utf8.encode('{}')),
        ]),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    await expectLater(
      archive.inspectArchive(
        archivePath: await _writeZip(temp, 'format.zip', [
          ArchiveFile.bytes(
            localInstanceArchiveManifestName,
            _manifestBytes(format: 'other-format'),
          ),
        ]),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    await expectLater(
      archive.inspectArchive(
        archivePath: await _writeZip(temp, 'version.zip', [
          ArchiveFile.bytes(
            localInstanceArchiveManifestName,
            _manifestBytes(version: 2),
          ),
        ]),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    await expectLater(
      archive.inspectArchive(
        archivePath: await _writeZip(temp, 'invalid-manifest.zip', [
          ArchiveFile.bytes(
            localInstanceArchiveManifestName,
            utf8.encode('{bad'),
          ),
        ]),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    final broken = p.join(temp.path, 'broken.zip');
    await File(broken).writeAsBytes(utf8.encode('not a zip'));
    await expectLater(
      archive.inspectArchive(archivePath: broken),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
  });

  test('执行大小、文件数与单文件限制', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-archive-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final archive = const LocalInstanceDataArchive();
    final manifest = ArchiveFile.bytes(
      localInstanceArchiveManifestName,
      _manifestBytes(),
    );
    final archivePath = await _writeZip(temp, 'limits.zip', [
      manifest,
      ArchiveFile.bytes('conf/a.txt', utf8.encode('12345')),
      ArchiveFile.bytes('conf/b.txt', utf8.encode('67890')),
    ]);
    final length = await File(archivePath).length();
    await expectLater(
      archive.inspectArchive(
        archivePath: archivePath,
        limits: LocalInstanceArchiveLimits(maxArchiveBytes: length - 1),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    await expectLater(
      archive.inspectArchive(
        archivePath: archivePath,
        limits: const LocalInstanceArchiveLimits(maxFileCount: 1),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    await expectLater(
      archive.inspectArchive(
        archivePath: archivePath,
        limits: const LocalInstanceArchiveLimits(maxSingleEntryBytes: 4),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    await expectLater(
      archive.inspectArchive(
        archivePath: archivePath,
        limits: const LocalInstanceArchiveLimits(maxExtractedBytes: 9),
      ),
      throwsA(isA<LocalInstanceArchiveException>()),
    );
    final ok = await archive.inspectArchive(
      archivePath: archivePath,
      limits: const LocalInstanceArchiveLimits(
        maxFileCount: 2,
        maxSingleEntryBytes: 5,
        maxExtractedBytes: 10,
        maxArchiveBytes: 1024 * 1024,
      ),
    );
    expect(ok.fileCount, 2);
    expect(ok.totalBytes, 10);
  });

  test('writeDirectoryZip 打包目录且不写入清单', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-zip-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final source = Directory(p.join(temp.path, 'folder'));
    await _writeFile(p.join(source.path, 'a.txt'), 'hello');
    await _writeFile(p.join(source.path, 'sub', 'b.txt'), 'world');
    await Directory(p.join(source.path, 'empty')).create(recursive: true);
    final destination = p.join(temp.path, 'folder.zip');
    final archive = const LocalInstanceDataArchive();
    await archive.writeDirectoryZip(
      sourceDirectory: source.path,
      destinationPath: destination,
    );
    final input = InputFileStream(destination);
    final decoded = ZipDecoder().decodeStream(input, verify: true);
    final names = decoded.map((e) => e.name).toList();
    expect(names, contains('a.txt'));
    expect(names, contains('sub/b.txt'));
    expect(names, contains('empty/'));
    expect(names, isNot(contains(localInstanceArchiveManifestName)));
    final file = decoded.files.firstWhere((entry) => entry.name == 'a.txt');
    expect(utf8.decode(file.content), 'hello');
    await input.close();
  });
}
