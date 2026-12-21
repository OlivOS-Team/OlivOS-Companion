import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/app_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/userdata_file_manager.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.supportPath);

  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

Future<void> _writeFile(String path, String content) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

Matcher _fileError(UserdataFileErrorCode code) {
  return throwsA(
    isA<UserdataFileException>().having((error) => error.code, 'code', code),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late Directory root;
  late UserdataFileManager manager;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('olivos-fm-');
    root = Directory(p.join(temp.path, 'userdata'));
    await root.create(recursive: true);
    manager = UserdataFileManager(
      roots: [UserdataRoot(id: 'userdata', path: root.path, isPrimary: true)],
    );
  });

  tearDown(() async {
    if (await temp.exists()) {
      try {
        await temp.delete(recursive: true);
      } catch (_) {
        // Windows may briefly hold handles after test failures.
      }
    }
  });

  test('列出目录并把文件夹排在文件前', () async {
    await _writeFile(p.join(root.path, 'b.txt'), 'hello');
    await _writeFile(p.join(root.path, 'a.txt'), 'hi');
    await Directory(p.join(root.path, 'zdir')).create();
    await Directory(p.join(root.path, 'adir')).create();

    final entries = await manager.listDirectory(root.path);

    expect(entries.map((entry) => entry.name).toList(), [
      'adir',
      'zdir',
      'a.txt',
      'b.txt',
    ]);
    expect(entries[0].isDirectory, isTrue);
    expect(entries.last.size, 5);
    expect(entries.last.isSymbolicLink, isFalse);
  });

  test('新建文件夹、重命名、删除及名称与冲突校验', () async {
    final created = await manager.createDirectory(
      parentPath: root.path,
      name: '新建 文件夹',
    );
    expect(Directory(created).existsSync(), isTrue);
    expect(created, p.join(root.path, '新建 文件夹'));

    await _writeFile(p.join(created, 'a.txt'), 'a');
    final renamed = await manager.rename(path: created, newName: '改名为b');
    expect(Directory(created).existsSync(), isFalse);
    expect(Directory(renamed).existsSync(), isTrue);
    expect(File(p.join(renamed, 'a.txt')).existsSync(), isTrue);

    await expectLater(
      manager.createDirectory(parentPath: root.path, name: '改名为b'),
      _fileError(UserdataFileErrorCode.conflict),
    );
    await Directory(p.join(root.path, 'x')).create();
    await expectLater(
      manager.rename(path: renamed, newName: 'x'),
      _fileError(UserdataFileErrorCode.conflict),
    );
    await expectLater(
      manager.createDirectory(parentPath: root.path, name: '../evil'),
      _fileError(UserdataFileErrorCode.invalidName),
    );
    await expectLater(
      manager.createDirectory(parentPath: root.path, name: 'a/b'),
      _fileError(UserdataFileErrorCode.invalidName),
    );
    await expectLater(
      manager.createDirectory(parentPath: root.path, name: 'CON'),
      _fileError(UserdataFileErrorCode.invalidName),
    );
    await expectLater(
      manager.createDirectory(parentPath: root.path, name: 'bad.'),
      _fileError(UserdataFileErrorCode.invalidName),
    );
    await expectLater(
      manager.delete(path: root.path),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
    await expectLater(
      manager.listDirectory(p.join(temp.path, 'outside')),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
    await expectLater(
      manager.listDirectory(p.join(root.path, '..', 'outside')),
      _fileError(UserdataFileErrorCode.invalidPath),
    );

    await manager.delete(path: renamed);
    expect(Directory(renamed).existsSync(), isFalse);
  });

  test('受保护的应用关键路径禁止修改但允许读取和列出', () async {
    final instancesJson = p.join(root.path, 'instances.json');
    final settingsJson = p.join(root.path, 'settings.json');
    final webViewFile = p.join(root.path, 'WebView2', 'cache.dat');
    final secureFile = p.join(root.path, 'flutter_secure_storage.dat');
    await _writeFile(instancesJson, '[]');
    await _writeFile(settingsJson, '{}');
    await _writeFile(webViewFile, 'cache');
    await _writeFile(secureFile, 'secret');

    expect(manager.isProtectedPath(instancesJson), isTrue);
    expect(manager.isProtectedPath(settingsJson), isTrue);
    expect(manager.isProtectedPath(webViewFile), isTrue);
    expect(manager.isProtectedPath(secureFile), isTrue);
    expect(manager.isProtectedPath(p.join(root.path, 'normal.txt')), isFalse);
    expect(manager.isProtectedPath(p.join(root.path, 'WebView2')), isTrue);

    final entries = await manager.listDirectory(root.path);
    expect(entries.map((entry) => entry.name), contains('WebView2'));

    await expectLater(
      manager.delete(path: instancesJson),
      _fileError(UserdataFileErrorCode.protected),
    );
    await expectLater(
      manager.rename(path: settingsJson, newName: 'other.json'),
      _fileError(UserdataFileErrorCode.protected),
    );
    await expectLater(
      manager.delete(path: p.join(root.path, 'WebView2')),
      _fileError(UserdataFileErrorCode.protected),
    );
    await expectLater(
      manager.createDirectory(parentPath: root.path, name: 'WebView2'),
      _fileError(UserdataFileErrorCode.protected),
    );
    await expectLater(
      manager.createDirectory(
        parentPath: p.join(root.path, 'WebView2'),
        name: 'child',
      ),
      _fileError(UserdataFileErrorCode.protected),
    );
    await expectLater(
      manager.uploadFile(
        targetDirectory: root.path,
        fileName: 'instances.json',
        source: Stream.value(utf8.encode('bad')),
        conflictPolicy: UserdataConflictPolicy.overwrite,
      ),
      _fileError(UserdataFileErrorCode.protected),
    );

    final info = await manager.previewInfo(instancesJson);
    expect(info.kind, UserdataFileKind.text);
    expect(info.size, 2);
    final text = await manager.readTextPreview(instancesJson);
    expect(text.content, '[]');
  });

  test('上传文件支持自动重命名、跳过与覆盖，并在失败时清理临时文件', () async {
    await _writeFile(p.join(root.path, 'a.txt'), 'old');
    final progress = <(int, int?)>[];

    final conflictSkip = await manager.uploadFile(
      targetDirectory: root.path,
      fileName: 'a.txt',
      source: Stream.value(utf8.encode('new')),
      conflictPolicy: UserdataConflictPolicy.skip,
    );
    expect(conflictSkip.skipped, isTrue);
    expect(File(p.join(root.path, 'a.txt')).readAsStringSync(), 'old');

    final renamed = await manager.uploadFile(
      targetDirectory: root.path,
      fileName: 'a.txt',
      source: Stream.value(utf8.encode('renamed')),
      totalBytes: 7,
      conflictPolicy: UserdataConflictPolicy.autoRename,
      onProgress: (processed, total) => progress.add((processed, total)),
    );
    expect(renamed.skipped, isFalse);
    expect(renamed.entry?.name, 'a (1).txt');
    expect(File(p.join(root.path, 'a (1).txt')).readAsStringSync(), 'renamed');
    expect(progress.last, (7, 7));

    await manager.uploadFile(
      targetDirectory: root.path,
      fileName: 'a.txt',
      source: Stream.fromIterable([
        utf8.encode('over'),
        utf8.encode('written'),
      ]),
      totalBytes: 11,
      conflictPolicy: UserdataConflictPolicy.overwrite,
    );
    expect(File(p.join(root.path, 'a.txt')).readAsStringSync(), 'overwritten');

    await expectLater(
      manager.uploadFile(
        targetDirectory: root.path,
        fileName: 'bad:name.txt',
        source: Stream.value(utf8.encode('x')),
      ),
      _fileError(UserdataFileErrorCode.invalidName),
    );

    Stream<List<int>> failingStream() async* {
      yield utf8.encode('partial');
      throw StateError('network broken');
    }

    await expectLater(
      manager.uploadFile(
        targetDirectory: root.path,
        fileName: 'broken.txt',
        source: failingStream(),
      ),
      _fileError(UserdataFileErrorCode.generic),
    );
    expect(File(p.join(root.path, 'broken.txt')).existsSync(), isFalse);
    expect(
      root.listSync().where(
        (entity) => p.basename(entity.path).startsWith('.upload-'),
      ),
      isEmpty,
    );
  });

  test('运行中实例路径与共享资源目录受保护', () async {
    final instanceDir = p.join(root.path, 'olivos', 'instances', 'local-1');
    final sourceDir = p.join(root.path, 'olivos', 'sources', 'tag');
    await _writeFile(p.join(instanceDir, 'data', 'conf', 'config.json'), '{}');
    await _writeFile(p.join(sourceDir, 'main.py'), 'pass');
    final directories = LocalDirectories(
      root: Directory(p.join(root.path, 'olivos')),
      sources: Directory(p.join(root.path, 'olivos', 'sources')),
      instances: Directory(p.join(root.path, 'olivos', 'instances')),
      runtimes: Directory(p.join(root.path, 'olivos', 'runtimes')),
      cache: Directory(p.join(root.path, 'olivos', 'cache')),
    );
    final profile = InstanceProfile(
      id: 'local-1',
      name: 'local',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'tag',
        sourceDir: sourceDir,
        instanceDir: instanceDir,
        port: 20480,
      ),
    );
    final protection = UserdataProtection.fromInstances(
      profiles: [profile],
      states: const {
        'local-1': LocalInstanceState(status: LocalInstanceStateStatus.running),
      },
      directories: directories,
    );
    expect(protection.hasRunningInstances, isTrue);
    expect(protection.blockedWriteRoots, containsAll([instanceDir, sourceDir]));
    expect(protection.blockedSharedRoots, contains(directories.sources.path));

    final configFile = p.join(instanceDir, 'data', 'conf', 'config.json');
    await expectLater(
      manager.delete(path: configFile, protection: protection),
      _fileError(UserdataFileErrorCode.busy),
    );
    await expectLater(
      manager.rename(
        path: configFile,
        newName: 'other.json',
        protection: protection,
      ),
      _fileError(UserdataFileErrorCode.busy),
    );
    await expectLater(
      manager.uploadFile(
        targetDirectory: p.join(instanceDir, 'data'),
        fileName: 'x.txt',
        source: Stream.value(utf8.encode('x')),
        protection: protection,
      ),
      _fileError(UserdataFileErrorCode.busy),
    );
    await expectLater(
      manager.createDirectory(
        parentPath: instanceDir,
        name: 'new',
        protection: protection,
      ),
      _fileError(UserdataFileErrorCode.busy),
    );
    expect(File(configFile).readAsStringSync(), '{}');
    await expectLater(manager.listDirectory(instanceDir), completes);

    final sharedFile = p.join(sourceDir, 'main.py');
    await expectLater(
      manager.delete(path: sharedFile, protection: protection),
      _fileError(UserdataFileErrorCode.busy),
    );
    await expectLater(
      manager.rename(
        path: sharedFile,
        newName: 'other.py',
        protection: protection,
      ),
      _fileError(UserdataFileErrorCode.busy),
    );
    final outsideDir = Directory(p.join(root.path, 'olivos', 'other'));
    await outsideDir.create(recursive: true);
    await manager.createDirectory(
      parentPath: outsideDir.path,
      name: 'allowed',
      protection: protection,
    );
    expect(Directory(p.join(outsideDir.path, 'allowed')).existsSync(), isTrue);
    expect(manager.mayInvalidateInstances(instanceDir), isTrue);
    expect(manager.mayInvalidateInstances(sourceDir), isTrue);
    expect(manager.mayInvalidateInstances(outsideDir.path), isFalse);
  });

  test('符号链接不能逃逸出允许根，嵌套链接同样被拒绝', () async {
    final outside = Directory(p.join(temp.path, 'outside'));
    await outside.create(recursive: true);
    await _writeFile(p.join(outside.path, 'secret.txt'), 'secret');
    final linkPath = p.join(root.path, 'escape');
    try {
      await Link(linkPath).create(outside.path);
    } catch (_) {
      // Symlink creation may require privileges on Windows; skip that portion.
      return;
    }

    final entries = await manager.listDirectory(root.path);
    final linkEntry = entries.firstWhere((entry) => entry.name == 'escape');
    expect(linkEntry.isSymbolicLink, isTrue);
    await expectLater(
      manager.previewInfo(p.join(linkPath, 'secret.txt')),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
    await expectLater(
      manager.listDirectory(p.join(linkPath, 'secret.txt')),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
    await expectLater(
      manager.createDirectory(parentPath: p.join(linkPath, 'sub'), name: 'x'),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
  });

  test('复制文件与打包目录下载保持内容并清理临时文件', () async {
    final sourceDir = Directory(p.join(root.path, 'docs'));
    await _writeFile(p.join(sourceDir.path, 'a.txt'), 'hello');
    await _writeFile(p.join(sourceDir.path, 'sub', 'b.txt'), 'world');
    final outDir = Directory(p.join(temp.path, 'out'));
    await outDir.create();

    final downloadPath = p.join(outDir.path, 'a-copy.txt');
    final progress = <(int, int?)>[];
    final saved = await manager.copyFileTo(
      sourcePath: p.join(sourceDir.path, 'a.txt'),
      destinationPath: downloadPath,
      onProgress: (processed, total) => progress.add((processed, total)),
    );
    expect(saved, p.normalize(p.absolute(downloadPath)));
    expect(File(downloadPath).readAsStringSync(), 'hello');
    expect(progress.last, (5, 5));
    expect(
      outDir.listSync().where(
        (entity) => p.basename(entity.path).contains('.tmp-'),
      ),
      isEmpty,
    );
    await expectLater(
      manager.copyFileTo(
        sourcePath: p.join(sourceDir.path, 'a.txt'),
        destinationPath: p.join(sourceDir.path, 'a.txt'),
      ),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
    await expectLater(
      manager.copyFileTo(
        sourcePath: sourceDir.path,
        destinationPath: p.join(outDir.path, 'dir.txt'),
      ),
      _fileError(UserdataFileErrorCode.isDirectory),
    );

    final zipPath = p.join(outDir.path, 'docs.zip');
    final zipProgress = <(int, int?)>[];
    await manager.zipDirectoryTo(
      sourceDirectory: sourceDir.path,
      destinationPath: zipPath,
      onProgress: (processed, total) => zipProgress.add((processed, total)),
    );
    expect(zipProgress, isNotEmpty);
    final input = InputFileStream(zipPath);
    final decoded = ZipDecoder().decodeStream(input, verify: true);
    final names = decoded.map((entry) => entry.name).toList();
    expect(names, contains('a.txt'));
    expect(names, contains('sub/b.txt'));
    final entry = decoded.files.firstWhere((file) => file.name == 'sub/b.txt');
    expect(utf8.decode(entry.content), 'world');
    await input.close();
    await expectLater(
      manager.zipDirectoryTo(
        sourceDirectory: sourceDir.path,
        destinationPath: p.join(sourceDir.path, 'inside.zip'),
      ),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
  });

  test('文本预览支持 UTF-8、截断、二进制拒绝与空文件', () async {
    final utf8File = p.join(root.path, 'a.txt');
    await _writeFile(utf8File, '\uFEFF你好\r\nworld');
    final info = await manager.previewInfo(utf8File);
    expect(info.kind, UserdataFileKind.text);
    expect(info.mimeType, 'text/plain');
    final preview = await manager.readTextPreview(utf8File);
    expect(preview.content, '你好\r\nworld');
    expect(preview.truncated, isFalse);
    expect(preview.totalBytes, utf8.encode('\uFEFF你好\r\nworld').length);

    final truncated = await manager.readTextPreview(utf8File, maxBytes: 5);
    expect(truncated.truncated, isTrue);
    expect(truncated.totalBytes, preview.totalBytes);

    final emptyFile = p.join(root.path, 'empty.log');
    await File(emptyFile).writeAsBytes(const []);
    final empty = await manager.readTextPreview(emptyFile);
    expect(empty.content, isEmpty);
    expect(empty.totalBytes, 0);

    final binaryFile = p.join(root.path, 'binary.txt');
    await File(binaryFile).writeAsBytes(utf8.encode('abc\u0000def'));
    await expectLater(
      manager.readTextPreview(binaryFile),
      _fileError(UserdataFileErrorCode.unsupported),
    );

    final controlFile = p.join(root.path, 'control.txt');
    await File(controlFile)
        .writeAsBytes(List<int>.generate(20, (index) => index < 10 ? 1 : 65));
    await expectLater(
      manager.readTextPreview(controlFile),
      _fileError(UserdataFileErrorCode.unsupported),
    );

    final imageInfo = await manager.previewInfo(await () async {
      final imagePath = p.join(root.path, 'pic.png');
      await File(imagePath).writeAsBytes([1, 2, 3]);
      return imagePath;
    }());
    expect(imageInfo.kind, UserdataFileKind.image);
    expect(imageInfo.mimeType, 'image/png');
  });

  test('按扩展名分类图片、文本、音频、视频与其他文件', () {
    for (final name in ['a.png', 'b.JPG', 'c.gif', 'd.webp', 'e.bmp']) {
      expect(
        userdataFileKindForName(name),
        UserdataFileKind.image,
        reason: name,
      );
    }
    for (final name in ['a.txt', 'b.json', 'c.yaml', 'd.md', 'e.csv', 'f.py']) {
      expect(
        userdataFileKindForName(name),
        UserdataFileKind.text,
        reason: name,
      );
    }
    for (final name in ['a.mp3', 'b.wav', 'c.flac', 'd.opus']) {
      expect(
        userdataFileKindForName(name),
        UserdataFileKind.audio,
        reason: name,
      );
    }
    for (final name in ['a.mp4', 'b.webm', 'c.mkv', 'd.mov']) {
      expect(
        userdataFileKindForName(name),
        UserdataFileKind.video,
        reason: name,
      );
    }
    for (final name in ['a.bin', 'noext', 'a.pdf']) {
      expect(
        userdataFileKindForName(name),
        UserdataFileKind.other,
        reason: name,
      );
    }
  });

  test('UserdataFileManager.resolve 支持额外实例目录根并保留标签', () async {
    final primary = Directory(p.join(temp.path, 'primary'));
    await primary.create(recursive: true);
    final instanceDir = Directory(p.join(temp.path, 'custom', 'instance-1'));
    await instanceDir.create(recursive: true);
    await _writeFile(p.join(instanceDir.path, 'config.txt'), 'ok');
    AppPaths.resetForTesting();
    final fakePaths = _FakePathProvider(p.join(temp.path, 'support'));
    await AppPaths.initialize(
      environment: AppPathsEnvironment(
        isWindows: false,
        resolvedExecutable: p.join(temp.path, 'olivos_companion'),
        environment: const {},
        pathProvider: fakePaths,
      ),
    );
    final settingsStore = SettingsStore(dataDirectory: temp);
    final resolved = await UserdataFileManager.resolve(
      settingsStore: settingsStore,
      primaryRootOverride: primary,
      extraRoots: [
        UserdataRoot(
          id: 'instance-local-1',
          path: instanceDir.path,
          label: '我的实例',
        ),
      ],
    );
    final extra = resolved.roots.firstWhere(
      (root) => root.id == 'instance-local-1',
    );
    expect(extra.label, '我的实例');
    expect(extra.isPrimary, isFalse);
    final entries = await resolved.listDirectory(instanceDir.path);
    expect(entries.map((entry) => entry.name), contains('config.txt'));
    await expectLater(
      resolved.listDirectory(p.join(temp.path, 'custom', 'outside')),
      _fileError(UserdataFileErrorCode.invalidPath),
    );
    AppPaths.resetForTesting();
  });
}
