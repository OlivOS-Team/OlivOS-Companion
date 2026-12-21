import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../core/system_file_launcher.dart';
import '../models/instance_profile.dart';
import 'local_data_archive.dart';
import 'local_instance_runtime.dart';
import 'settings_store.dart';

enum UserdataFileKind { image, text, audio, video, other }

enum UserdataFileErrorCode {
  notFound,
  permissionDenied,
  invalidPath,
  invalidName,
  conflict,
  protected,
  busy,
  locked,
  notDirectory,
  isDirectory,
  unsupported,
  generic,
}

class UserdataFileException implements Exception {
  const UserdataFileException(
    this.message, {
    this.code = UserdataFileErrorCode.generic,
  });

  final String message;
  final UserdataFileErrorCode code;

  @override
  String toString() => 'UserdataFileException: $message';
}

enum UserdataConflictPolicy { overwrite, autoRename, skip }

typedef UserdataTransferProgress = void Function(
  int processedBytes,
  int? totalBytes,
);

class UserdataRoot {
  const UserdataRoot({
    required this.id,
    required this.path,
    this.isPrimary = false,
    this.label,
  });

  final String id;
  final String path;
  final bool isPrimary;
  final String? label;
}

class UserdataEntry {
  const UserdataEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.isSymbolicLink,
    required this.size,
    required this.modifiedAt,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final bool isSymbolicLink;
  final int size;
  final DateTime modifiedAt;
}

class UserdataUploadResult {
  const UserdataUploadResult({this.entry, this.skipped = false});

  final UserdataEntry? entry;
  final bool skipped;
}

class UserdataTextPreview {
  const UserdataTextPreview({
    required this.content,
    required this.totalBytes,
    required this.truncated,
  });

  final String content;
  final int totalBytes;
  final bool truncated;
}

class UserdataPreviewInfo {
  const UserdataPreviewInfo({
    required this.path,
    required this.name,
    required this.size,
    required this.modifiedAt,
    required this.kind,
    required this.mimeType,
  });

  final String path;
  final String name;
  final int size;
  final DateTime modifiedAt;
  final UserdataFileKind kind;
  final String mimeType;
}

class UserdataProtection {
  const UserdataProtection({
    this.blockedWriteRoots = const <String>[],
    this.blockedSharedRoots = const <String>[],
    this.hasRunningInstances = false,
  });

  final List<String> blockedWriteRoots;
  final List<String> blockedSharedRoots;
  final bool hasRunningInstances;

  factory UserdataProtection.fromInstances({
    required Iterable<InstanceProfile> profiles,
    required Map<String, LocalInstanceState> states,
    LocalDirectories? directories,
  }) {
    final activeRoots = <String>[];
    var hasRunning = false;
    for (final profile in profiles) {
      final config = profile.local;
      if (!profile.isLocal || config == null) continue;
      final state = states[profile.id];
      if (state == null || (!state.isRunning && !state.isTransitioning)) {
        continue;
      }
      hasRunning = true;
      activeRoots.add(config.instanceDir);
      if (config.sourceDir.trim().isNotEmpty) {
        activeRoots.add(config.sourceDir.trim());
      }
      if (config.isRelease) {
        activeRoots.add(LocalInstancePaths(config).runtimeDirectory);
      }
    }
    final sharedRoots = <String>[];
    if (hasRunning && directories != null) {
      sharedRoots.addAll(<String>[
        directories.sources.path,
        directories.runtimes.path,
        directories.cache.path,
      ]);
    }
    return UserdataProtection(
      blockedWriteRoots: activeRoots,
      blockedSharedRoots: sharedRoots,
      hasRunningInstances: hasRunning,
    );
  }
}

/// File operations confined to the application's userdata directories.
class UserdataFileManager {
  UserdataFileManager({
    required List<UserdataRoot> roots,
    this.localDirectories,
  }) : assert(roots.isNotEmpty),
       roots = List<UserdataRoot>.unmodifiable(roots);

  final List<UserdataRoot> roots;
  final LocalDirectories? localDirectories;

  static const protectedTopLevelNames = <String>{
    'instances.json',
    'settings.json',
    'flutter_secure_storage.dat',
    'webview2',
    'local-runtime-service.json',
  };

  static Future<UserdataFileManager> resolve({
    SettingsStore? settingsStore,
    Directory? primaryRootOverride,
    List<UserdataRoot> extraRoots = const <UserdataRoot>[],
  }) async {
    final store = settingsStore ?? SettingsStore();
    final localStorage = await store.loadLocalStorageSettings();
    final localDirectories = await LocalDirectories.resolve(localStorage);
    final primary =
        primaryRootOverride ?? await AppPaths.userdataRootDirectory();
    try {
      await primary.create(recursive: true);
    } catch (error) {
      throw _mapError(error, '创建数据目录');
    }
    final primaryPath = p.normalize(p.absolute(primary.path));
    final result = <UserdataRoot>[
      UserdataRoot(id: 'userdata', path: primaryPath, isPrimary: true),
    ];
    void addRoot(String id, String path) {
      final normalized = p.normalize(p.absolute(path));
      if (_isWithinPath(normalized, primaryPath) ||
          _isWithinPath(primaryPath, normalized)) {
        return;
      }
      if (result.any((root) => _samePath(root.path, normalized))) return;
      result.add(UserdataRoot(id: id, path: normalized));
    }

    addRoot('local-root', localDirectories.root.path);
    addRoot('sources', localDirectories.sources.path);
    addRoot('instances', localDirectories.instances.path);
    addRoot('runtimes', localDirectories.runtimes.path);
    addRoot('cache', localDirectories.cache.path);
    for (final extra in extraRoots) {
      final rawPath = extra.path.trim();
      if (rawPath.isEmpty) continue;
      final normalized = p.normalize(p.absolute(rawPath));
      if (result.any(
        (root) =>
            _samePath(root.path, normalized) ||
            _isWithinPath(normalized, root.path) ||
            _isWithinPath(root.path, normalized),
      )) {
        continue;
      }
      result.add(
        UserdataRoot(id: extra.id, path: normalized, label: extra.label),
      );
    }
    return UserdataFileManager(
      roots: result,
      localDirectories: localDirectories,
    );
  }

  String get primaryRootPath => roots.first.path;

  bool isProtectedPath(String path) {
    final normalized = p.normalize(p.absolute(path.trim()));
    final relative = _relativeKeyFor(normalized);
    if (relative == null || relative.isEmpty) return false;
    final top = relative.split('/').first.toLowerCase();
    return protectedTopLevelNames.contains(top) ||
        top.contains('secure_storage');
  }

  /// Whether [path] looks like an instance data/source path that should show
  /// an extra warning in destructive confirmations.
  bool mayInvalidateInstances(String path) {
    final normalized = p.normalize(p.absolute(path.trim()));
    final relative = _relativeKeyFor(normalized);
    if (relative == null) return false;
    final segments = relative.split('/');
    for (var i = 0; i < segments.length - 1; i++) {
      final segment = segments[i].toLowerCase();
      if (segment == 'instances' ||
          segment == 'sources' ||
          segment == 'runtimes') {
        return true;
      }
    }
    return false;
  }

  Future<List<UserdataEntry>> listDirectory(String path) async {
    try {
      final resolved = await _resolvePath(
        path,
        allowMissing: false,
        allowRoot: true,
        operation: '读取目录',
      );
      final type = await FileSystemEntity.type(resolved);
      if (type == FileSystemEntityType.notFound) {
        throw const UserdataFileException(
          '目录不存在',
          code: UserdataFileErrorCode.notFound,
        );
      }
      if (type != FileSystemEntityType.directory) {
        throw const UserdataFileException(
          '目标不是目录',
          code: UserdataFileErrorCode.notDirectory,
        );
      }
      final directory = Directory(resolved);
      final entries = <UserdataEntry>[];
      await for (final entity in directory.list(followLinks: false)) {
        entries.add(await _entryFromPath(entity.path));
      }
      entries.sort((a, b) {
        if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        if (byName != 0) return byName;
        return a.name.compareTo(b.name);
      });
      return entries;
    } catch (error) {
      throw _mapError(error, '读取目录');
    }
  }

  Future<String> createDirectory({
    required String parentPath,
    required String name,
    UserdataProtection protection = const UserdataProtection(),
  }) async {
    try {
      _validateName(name);
      final parent = await _resolvePath(
        parentPath,
        allowMissing: false,
        allowRoot: true,
        operation: '创建文件夹',
      );
      final parentType = await FileSystemEntity.type(parent);
      if (parentType != FileSystemEntityType.directory) {
        throw const UserdataFileException(
          '父目录不存在或不是目录',
          code: UserdataFileErrorCode.notDirectory,
        );
      }
      final target = p.join(parent, name);
      await _resolvePath(
        target,
        allowMissing: true,
        allowRoot: false,
        operation: '创建文件夹',
      );
      _assertMutable(target, protection);
      final existingType = await FileSystemEntity.type(
        target,
        followLinks: false,
      );
      if (existingType != FileSystemEntityType.notFound) {
        throw const UserdataFileException(
          '同名文件或文件夹已存在',
          code: UserdataFileErrorCode.conflict,
        );
      }
      await Directory(target).create();
      return target;
    } catch (error) {
      throw _mapError(error, '创建文件夹');
    }
  }

  Future<String> rename({
    required String path,
    required String newName,
    UserdataProtection protection = const UserdataProtection(),
  }) async {
    try {
      _validateName(newName);
      final source = await _resolvePath(
        path,
        allowMissing: false,
        allowRoot: false,
        operation: '重命名',
      );
      _assertMutable(source, protection, deletingOrRenaming: true);
      final sourceType = await FileSystemEntity.type(
        source,
        followLinks: false,
      );
      if (sourceType == FileSystemEntityType.notFound) {
        throw const UserdataFileException(
          '文件或文件夹不存在',
          code: UserdataFileErrorCode.notFound,
        );
      }
      final target = p.join(p.dirname(source), newName);
      if (_samePath(source, target)) return source;
      await _resolvePath(
        target,
        allowMissing: true,
        allowRoot: false,
        operation: '重命名',
      );
      _assertMutable(target, protection);
      final existingType = await FileSystemEntity.type(
        target,
        followLinks: false,
      );
      if (existingType != FileSystemEntityType.notFound) {
        throw const UserdataFileException(
          '同名文件或文件夹已存在',
          code: UserdataFileErrorCode.conflict,
        );
      }
      switch (sourceType) {
        case FileSystemEntityType.directory:
          await Directory(source).rename(target);
        case FileSystemEntityType.link:
          await Link(source).rename(target);
        case FileSystemEntityType.file:
          await File(source).rename(target);
        default:
          throw const UserdataFileException(
            '不支持的文件类型',
            code: UserdataFileErrorCode.unsupported,
          );
      }
      return target;
    } catch (error) {
      throw _mapError(error, '重命名');
    }
  }

  Future<void> delete({
    required String path,
    UserdataProtection protection = const UserdataProtection(),
  }) async {
    try {
      final target = await _resolvePath(
        path,
        allowMissing: false,
        allowRoot: false,
        operation: '删除',
      );
      _assertMutable(target, protection, deletingOrRenaming: true);
      final type = await FileSystemEntity.type(target, followLinks: false);
      switch (type) {
        case FileSystemEntityType.notFound:
          throw const UserdataFileException(
            '文件或文件夹不存在',
            code: UserdataFileErrorCode.notFound,
          );
        case FileSystemEntityType.directory:
          await Directory(target).delete(recursive: true);
        case FileSystemEntityType.link:
          await Link(target).delete();
        case FileSystemEntityType.file:
          await File(target).delete();
        default:
          throw const UserdataFileException(
            '不支持的文件类型',
            code: UserdataFileErrorCode.unsupported,
          );
      }
    } catch (error) {
      throw _mapError(error, '删除');
    }
  }

  Future<UserdataUploadResult> uploadFile({
    required String targetDirectory,
    required String fileName,
    required Stream<List<int>> source,
    int? totalBytes,
    UserdataConflictPolicy conflictPolicy = UserdataConflictPolicy.autoRename,
    UserdataProtection protection = const UserdataProtection(),
    UserdataTransferProgress? onProgress,
  }) async {
    File? temporary;
    IOSink? sink;
    try {
      _validateName(fileName);
      final directory = await _resolvePath(
        targetDirectory,
        allowMissing: false,
        allowRoot: true,
        operation: '上传文件',
      );
      final directoryType = await FileSystemEntity.type(directory);
      if (directoryType != FileSystemEntityType.directory) {
        throw const UserdataFileException(
          '目标目录不存在或不是目录',
          code: UserdataFileErrorCode.notDirectory,
        );
      }
      var target = p.join(directory, fileName);
      await _resolvePath(
        target,
        allowMissing: true,
        allowRoot: false,
        operation: '上传文件',
      );
      final existingType = await FileSystemEntity.type(
        target,
        followLinks: false,
      );
      if (existingType != FileSystemEntityType.notFound) {
        switch (conflictPolicy) {
          case UserdataConflictPolicy.skip:
            return const UserdataUploadResult(skipped: true);
          case UserdataConflictPolicy.autoRename:
            target = await _uniqueTargetPath(directory, fileName, protection);
          case UserdataConflictPolicy.overwrite:
            if (existingType == FileSystemEntityType.directory) {
              throw const UserdataFileException(
                '同名文件夹已存在，无法覆盖',
                code: UserdataFileErrorCode.conflict,
              );
            }
            _assertMutable(target, protection);
        }
      } else {
        _assertMutable(target, protection);
      }
      temporary = File(
        p.join(
          directory,
          '.upload-$pid-${DateTime.now().microsecondsSinceEpoch}.tmp',
        ),
      );
      sink = temporary.openWrite();
      var received = 0;
      await for (final chunk in source) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, totalBytes);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (totalBytes != null && totalBytes >= 0 && received != totalBytes) {
        throw const UserdataFileException(
          '上传文件不完整',
          code: UserdataFileErrorCode.generic,
        );
      }
      await _replaceFile(temporary, target);
      temporary = null;
      final entry = await _entryFromPath(target);
      return UserdataUploadResult(entry: entry);
    } catch (error) {
      try {
        await sink?.close();
      } catch (_) {
        // Ignore cleanup failure.
      }
      if (temporary != null && await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort temp cleanup.
        }
      }
      throw _mapError(error, '上传文件');
    }
  }

  Future<String> copyFileTo({
    required String sourcePath,
    required String destinationPath,
    UserdataTransferProgress? onProgress,
  }) async {
    IOSink? sink;
    File? temporary;
    try {
      final source = await _resolvePath(
        sourcePath,
        allowMissing: false,
        allowRoot: false,
        operation: '下载文件',
      );
      final sourceType = await FileSystemEntity.type(source);
      if (sourceType == FileSystemEntityType.notFound) {
        throw const UserdataFileException(
          '文件不存在',
          code: UserdataFileErrorCode.notFound,
        );
      }
      if (sourceType != FileSystemEntityType.file) {
        throw const UserdataFileException(
          '只能下载文件',
          code: UserdataFileErrorCode.isDirectory,
        );
      }
      final destination = _validateExternalDestination(destinationPath);
      if (_samePath(source, destination)) {
        throw const UserdataFileException(
          '保存位置不能与源文件相同',
          code: UserdataFileErrorCode.invalidPath,
        );
      }
      final sourceFile = File(source);
      final totalBytes = await sourceFile.length();
      await Directory(p.dirname(destination)).create(recursive: true);
      temporary = File(
        p.join(
          p.dirname(destination),
          '.${p.basename(destination)}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      sink = temporary.openWrite();
      var written = 0;
      await for (final chunk in sourceFile.openRead()) {
        sink.add(chunk);
        written += chunk.length;
        onProgress?.call(written, totalBytes);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      await _replaceFile(temporary, destination);
      temporary = null;
      return destination;
    } catch (error) {
      try {
        await sink?.close();
      } catch (_) {
        // Ignore cleanup failure.
      }
      if (temporary != null && await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort temp cleanup.
        }
      }
      throw _mapError(error, '下载文件');
    }
  }

  Future<String> zipDirectoryTo({
    required String sourceDirectory,
    required String destinationPath,
    UserdataTransferProgress? onProgress,
  }) async {
    try {
      final source = await _resolvePath(
        sourceDirectory,
        allowMissing: false,
        allowRoot: true,
        operation: '打包下载',
      );
      final sourceType = await FileSystemEntity.type(source);
      if (sourceType != FileSystemEntityType.directory) {
        throw const UserdataFileException(
          '目标不是目录',
          code: UserdataFileErrorCode.notDirectory,
        );
      }
      final destination = _validateExternalDestination(destinationPath);
      if (_isWithinPath(destination, source)) {
        throw const UserdataFileException(
          '保存位置不能位于要打包的目录内',
          code: UserdataFileErrorCode.invalidPath,
        );
      }
      await LocalInstanceDataArchive().writeDirectoryZip(
        sourceDirectory: source,
        destinationPath: destination,
        onProgress: (processed, total, bytes, totalBytes, current) {
          onProgress?.call(bytes, totalBytes);
        },
      );
      return destination;
    } catch (error) {
      if (error is LocalInstanceArchiveException) {
        throw UserdataFileException(error.message);
      }
      throw _mapError(error, '打包下载');
    }
  }

  Future<UserdataPreviewInfo> previewInfo(String path) async {
    try {
      final source = await _resolvePath(
        path,
        allowMissing: false,
        allowRoot: false,
        operation: '读取文件',
      );
      final type = await FileSystemEntity.type(source);
      if (type == FileSystemEntityType.notFound) {
        throw const UserdataFileException(
          '文件不存在',
          code: UserdataFileErrorCode.notFound,
        );
      }
      if (type == FileSystemEntityType.directory) {
        throw const UserdataFileException(
          '目标不是文件',
          code: UserdataFileErrorCode.isDirectory,
        );
      }
      final stat = await FileStat.stat(source);
      final name = p.basename(source);
      return UserdataPreviewInfo(
        path: source,
        name: name,
        size: stat.size,
        modifiedAt: stat.modified,
        kind: userdataFileKindForName(name),
        mimeType: mimeTypeForFileName(name) ?? 'application/octet-stream',
      );
    } catch (error) {
      throw _mapError(error, '读取文件');
    }
  }

  Future<UserdataTextPreview> readTextPreview(
    String path, {
    int maxBytes = 2 * 1024 * 1024,
  }) async {
    RandomAccessFile? raf;
    try {
      final source = await _resolvePath(
        path,
        allowMissing: false,
        allowRoot: false,
        operation: '读取文本',
      );
      final type = await FileSystemEntity.type(source);
      if (type != FileSystemEntityType.file) {
        throw const UserdataFileException(
          '只能预览文件',
          code: UserdataFileErrorCode.isDirectory,
        );
      }
      final file = File(source);
      final totalBytes = await file.length();
      final readLength = min(totalBytes, maxBytes);
      raf = await file.open();
      final bytes = readLength > 0 ? await raf.read(readLength) : <int>[];
      final truncated = totalBytes > maxBytes;
      if (_looksBinary(bytes)) {
        throw const UserdataFileException(
          '该文件看起来是二进制文件，无法以文本方式预览',
          code: UserdataFileErrorCode.unsupported,
        );
      }
      var content = utf8.decode(bytes, allowMalformed: true);
      if (content.startsWith('\uFEFF')) {
        content = content.substring(1);
      }
      return UserdataTextPreview(
        content: content,
        totalBytes: totalBytes,
        truncated: truncated,
      );
    } catch (error) {
      throw _mapError(error, '读取文本');
    } finally {
      try {
        await raf?.close();
      } catch (_) {
        // Ignore close failure.
      }
    }
  }

  Future<UserdataEntry> _entryFromPath(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    final name = p.basename(path);
    if (type == FileSystemEntityType.notFound) {
      throw const UserdataFileException(
        '文件或文件夹不存在',
        code: UserdataFileErrorCode.notFound,
      );
    }
    if (type == FileSystemEntityType.link) {
      DateTime modified;
      try {
        modified = (await FileStat.stat(path)).modified;
      } catch (_) {
        modified = DateTime.fromMillisecondsSinceEpoch(0);
      }
      return UserdataEntry(
        name: name,
        path: path,
        isDirectory: false,
        isSymbolicLink: true,
        size: 0,
        modifiedAt: modified,
      );
    }
    final stat = await FileStat.stat(path);
    return UserdataEntry(
      name: name,
      path: path,
      isDirectory: type == FileSystemEntityType.directory,
      isSymbolicLink: false,
      size: type == FileSystemEntityType.file ? stat.size : 0,
      modifiedAt: stat.modified,
    );
  }

  Future<String> _uniqueTargetPath(
    String directory,
    String fileName,
    UserdataProtection protection,
  ) async {
    final dot = fileName.lastIndexOf('.');
    final hasStemExtension = dot > 0 && dot < fileName.length - 1;
    final stem = hasStemExtension ? fileName.substring(0, dot) : fileName;
    final extension = hasStemExtension ? fileName.substring(dot) : '';
    for (var index = 1; index < 10000; index++) {
      final suffix = ' ($index)';
      final maxStem = max(1, 240 - extension.length - suffix.length);
      final trimmedStem = stem.length > maxStem
          ? stem.substring(0, maxStem)
          : stem;
      final candidateName = '$trimmedStem$suffix$extension';
      final candidate = p.join(directory, candidateName);
      await _resolvePath(
        candidate,
        allowMissing: true,
        allowRoot: false,
        operation: '上传文件',
      );
      final type = await FileSystemEntity.type(candidate, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        _assertMutable(candidate, protection);
        return candidate;
      }
    }
    throw const UserdataFileException(
      '无法生成不冲突的文件名',
      code: UserdataFileErrorCode.conflict,
    );
  }

  Future<void> _replaceFile(File temporary, String targetPath) async {
    try {
      await temporary.rename(targetPath);
    } catch (_) {
      final existing = File(targetPath);
      if (await existing.exists()) {
        await existing.delete();
      } else if (await Directory(targetPath).exists()) {
        throw const UserdataFileException(
          '目标位置是文件夹',
          code: UserdataFileErrorCode.conflict,
        );
      }
      await temporary.rename(targetPath);
    }
  }

  String _validateExternalDestination(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || trimmed.contains('\u0000')) {
      throw const UserdataFileException(
        '保存路径无效',
        code: UserdataFileErrorCode.invalidPath,
      );
    }
    return p.normalize(p.absolute(trimmed));
  }

  Future<String> _resolvePath(
    String rawPath, {
    required bool allowMissing,
    required bool allowRoot,
    required String operation,
  }) async {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || trimmed.contains('\u0000')) {
      throw const UserdataFileException(
        '路径无效',
        code: UserdataFileErrorCode.invalidPath,
      );
    }
    final normalized = p.normalize(p.absolute(trimmed));
    UserdataRoot? matchedRoot;
    var matchedRootKeyLength = -1;
    final normalizedKey = _compareKey(normalized);
    for (final root in roots) {
      final rootKey = _compareKey(root.path);
      if (_keyWithinOrSame(normalizedKey, rootKey) &&
          rootKey.length > matchedRootKeyLength) {
        matchedRoot = root;
        matchedRootKeyLength = rootKey.length;
      }
    }
    if (matchedRoot == null) {
      throw const UserdataFileException(
        '路径不在允许的目录范围内',
        code: UserdataFileErrorCode.invalidPath,
      );
    }
    final isRoot = _samePath(normalized, matchedRoot.path);
    if (isRoot && !allowRoot) {
      throw const UserdataFileException(
        '不能对根目录执行该操作',
        code: UserdataFileErrorCode.invalidPath,
      );
    }
    var probe = normalized;
    for (var depth = 0; depth < 128; depth++) {
      final type = await FileSystemEntity.type(probe, followLinks: false);
      if (type != FileSystemEntityType.notFound) break;
      final parent = p.dirname(probe);
      if (parent == probe) break;
      probe = parent;
    }
    final probeType = await FileSystemEntity.type(probe, followLinks: false);
    if (probeType != FileSystemEntityType.notFound) {
      String resolvedProbe;
      try {
        resolvedProbe = probeType == FileSystemEntityType.link
            ? await Link(probe).resolveSymbolicLinks()
            : await File(probe).resolveSymbolicLinks();
      } catch (error) {
        throw UserdataFileException(
          '路径无法解析：$error',
          code: UserdataFileErrorCode.invalidPath,
        );
      }
      final resolvedKey = _compareKey(resolvedProbe);
      final resolvedRoots = await _resolvedRootKeys();
      final allowed = resolvedRoots.any(
        (rootKey) => _keyWithinOrSame(resolvedKey, rootKey),
      );
      if (!allowed) {
        throw const UserdataFileException(
          '路径指向允许目录之外',
          code: UserdataFileErrorCode.invalidPath,
        );
      }
    }
    final exists = await FileSystemEntity.type(normalized, followLinks: false);
    if (!allowMissing && exists == FileSystemEntityType.notFound) {
      throw const UserdataFileException(
        '文件或文件夹不存在',
        code: UserdataFileErrorCode.notFound,
      );
    }
    return normalized;
  }

  Future<List<String>> _resolvedRootKeys() async {
    final result = <String>[];
    for (final root in roots) {
      try {
        final directory = Directory(root.path);
        if (await directory.exists()) {
          result.add(_compareKey(await directory.resolveSymbolicLinks()));
          continue;
        }
      } catch (_) {
        // Fall back to the configured root path.
      }
      result.add(_compareKey(root.path));
    }
    return result;
  }

  String? _relativeKeyFor(String normalizedPath) {
    UserdataRoot? matched;
    var matchedLength = -1;
    final pathKey = _compareKey(normalizedPath);
    for (final root in roots) {
      final rootKey = _compareKey(root.path);
      if (_keyWithinOrSame(pathKey, rootKey) &&
          rootKey.length > matchedLength) {
        matched = root;
        matchedLength = rootKey.length;
      }
    }
    if (matched == null) return null;
    final rootKey = _compareKey(matched.path);
    final key = _compareKey(normalizedPath);
    if (key == rootKey) return '';
    final start = rootKey.endsWith(p.separator)
        ? rootKey.length
        : rootKey.length + 1;
    if (start >= key.length) return '';
    return key.substring(start).replaceAll('\\', '/');
  }

  void _assertMutable(
    String path,
    UserdataProtection protection, {
    bool deletingOrRenaming = false,
  }) {
    if (isProtectedPath(path)) {
      throw const UserdataFileException(
        '该路径为应用受保护文件，不能修改或删除',
        code: UserdataFileErrorCode.protected,
      );
    }
    for (final root in protection.blockedWriteRoots) {
      if (_isWithinPath(path, root)) {
        throw const UserdataFileException(
          '实例正在运行，请先停止实例后再操作该路径',
          code: UserdataFileErrorCode.busy,
        );
      }
    }
    if (deletingOrRenaming && protection.hasRunningInstances) {
      for (final root in protection.blockedSharedRoots) {
        if (_isWithinPath(path, root)) {
          throw const UserdataFileException(
            '有本地实例正在运行，无法删除或重命名共享资源目录中的内容',
            code: UserdataFileErrorCode.busy,
          );
        }
      }
    }
  }

  void _validateName(String name) {
    if (name.isEmpty || name.trim() != name) {
      throw const UserdataFileException(
        '名称不能为空或包含首尾空格',
        code: UserdataFileErrorCode.invalidName,
      );
    }
    if (name == '.' || name == '..') {
      throw const UserdataFileException(
        '名称无效',
        code: UserdataFileErrorCode.invalidName,
      );
    }
    if (name.length > 255) {
      throw const UserdataFileException(
        '名称过长',
        code: UserdataFileErrorCode.invalidName,
      );
    }
    if (name.contains('/') ||
        name.contains('\\') ||
        RegExp(r'[\x00-\x1f<>:"|?*]').hasMatch(name)) {
      throw const UserdataFileException(
        '名称包含非法字符',
        code: UserdataFileErrorCode.invalidName,
      );
    }
    if (name.endsWith('.') || name.endsWith(' ')) {
      throw const UserdataFileException(
        '名称不能以点或空格结尾',
        code: UserdataFileErrorCode.invalidName,
      );
    }
    final upper = name.toUpperCase();
    final base = upper.split('.').first;
    if (base == 'CON' ||
        base == 'PRN' ||
        base == 'AUX' ||
        base == 'NUL' ||
        RegExp(r'^(COM|LPT)[1-9]$').hasMatch(base)) {
      throw const UserdataFileException(
        '名称为系统保留名称',
        code: UserdataFileErrorCode.invalidName,
      );
    }
  }

  bool _looksBinary(List<int> bytes) {
    if (bytes.isEmpty) return false;
    var control = 0;
    for (final byte in bytes) {
      if (byte == 0) return true;
      if (byte < 0x09 || (byte > 0x0d && byte < 0x20) || byte == 0x7f) {
        control++;
      }
    }
    return control / bytes.length > 0.1;
  }
}

UserdataFileKind userdataFileKindForName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return UserdataFileKind.other;
  final ext = name.substring(dot + 1).toLowerCase();
  if (const {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'}.contains(ext)) {
    return UserdataFileKind.image;
  }
  if (const {
    'txt',
    'log',
    'json',
    'yaml',
    'yml',
    'toml',
    'ini',
    'conf',
    'cfg',
    'xml',
    'html',
    'htm',
    'css',
    'js',
    'ts',
    'py',
    'dart',
    'md',
    'csv',
  }.contains(ext)) {
    return UserdataFileKind.text;
  }
  if (const {'mp3', 'wav', 'flac', 'm4a', 'aac', 'ogg', 'opus'}.contains(ext)) {
    return UserdataFileKind.audio;
  }
  if (const {'mp4', 'webm', 'mkv', 'mov', 'avi', 'm4v'}.contains(ext)) {
    return UserdataFileKind.video;
  }
  return UserdataFileKind.other;
}

String _compareKey(String path) {
  final normalized = p.normalize(p.absolute(path));
  final trimmed = normalized.length > 1 && normalized.endsWith(p.separator)
      ? normalized.substring(0, normalized.length - 1)
      : normalized;
  return Platform.isWindows ? trimmed.toLowerCase() : trimmed;
}

bool _keyWithinOrSame(String childKey, String parentKey) {
  if (childKey == parentKey) return true;
  final prefix = parentKey.endsWith(p.separator)
      ? parentKey
      : '$parentKey${p.separator}';
  return childKey.startsWith(prefix);
}

bool _isWithinPath(String child, String parent) =>
    _keyWithinOrSame(_compareKey(child), _compareKey(parent));

bool _samePath(String a, String b) => _compareKey(a) == _compareKey(b);

UserdataFileException _mapError(Object error, String action) {
  if (error is UserdataFileException) return error;
  if (error is FileSystemException) {
    final osCode = error.osError?.errorCode;
    final rawMessage = (error.osError?.message ?? error.message).toLowerCase();
    if (Platform.isWindows &&
        (osCode == 32 ||
            osCode == 33 ||
            rawMessage.contains('used by another process') ||
            rawMessage.contains('being used'))) {
      return const UserdataFileException(
        '文件正在被其他程序占用，请关闭后重试',
        code: UserdataFileErrorCode.locked,
      );
    }
    if (osCode == 5 ||
        osCode == 13 ||
        rawMessage.contains('access is denied') ||
        rawMessage.contains('permission denied')) {
      return const UserdataFileException(
        '没有权限访问该文件或目录',
        code: UserdataFileErrorCode.permissionDenied,
      );
    }
    if (osCode == 28 ||
        osCode == 112 ||
        rawMessage.contains('no space') ||
        rawMessage.contains('disk full')) {
      return const UserdataFileException('磁盘空间不足');
    }
    if (osCode == 2 || rawMessage.contains('cannot find')) {
      return const UserdataFileException(
        '文件或文件夹不存在',
        code: UserdataFileErrorCode.notFound,
      );
    }
    return UserdataFileException(
      '$action失败：${error.osError?.message ?? error.message}',
    );
  }
  return UserdataFileException('$action失败：$error');
}
