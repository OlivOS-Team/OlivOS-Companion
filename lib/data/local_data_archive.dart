import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../core/local_instance_paths.dart';
import '../models/instance_profile.dart';
import 'local_operation_cancellation.dart';

const String localInstanceArchiveManifestName = 'olivos-instance-data.json';
const String localInstanceArchiveFormat = 'olivos-companion-instance-data';
const int localInstanceArchiveVersion = 1;
const List<String> localInstanceArchiveRoots = <String>[
  'conf',
  'plugin',
  'data',
];
const List<String> localInstanceArchiveExcludedPaths = <String>[
  'conf/webui_auth.json',
  'conf/webui_token.txt',
  'plugin/cache/**',
  'plugin/tmp/**',
  'data/webui/listen.json',
  'lib/**',
  'logfile/**',
  '_MEI*/**',
  '*.tmp',
  '*.lock',
  'symlinks',
];

/// Progress for archive creation/extraction.
///
/// [currentPath] is a relative path in the archive or directory being
/// processed. Counts include files and directories as applicable.
typedef ArchiveProgressCallback = void Function(
  int processedEntries,
  int totalEntries,
  int processedBytes,
  int totalBytes,
  String? currentPath,
);

class LocalInstanceArchiveException implements Exception {
  const LocalInstanceArchiveException(this.message);

  final String message;

  @override
  String toString() => 'LocalInstanceArchiveException: $message';
}

class LocalInstanceArchiveLimits {
  const LocalInstanceArchiveLimits({
    this.maxArchiveBytes = 4 * 1024 * 1024 * 1024,
    this.maxExtractedBytes = 8 * 1024 * 1024 * 1024,
    this.maxSingleEntryBytes = 2 * 1024 * 1024 * 1024,
    this.maxFileCount = 100000,
  });

  final int maxArchiveBytes;
  final int maxExtractedBytes;
  final int maxSingleEntryBytes;
  final int maxFileCount;
}

class LocalInstanceArchiveManifest {
  const LocalInstanceArchiveManifest({
    required this.format,
    required this.version,
    required this.createdAt,
    required this.instanceName,
    required this.tag,
    required this.runtimeMode,
    required this.includedRoots,
    required this.excludedPaths,
    this.appVersion,
    this.commitSha,
  });

  final String format;
  final int version;
  final DateTime createdAt;
  final String? instanceName;
  final String tag;
  final String? commitSha;
  final LocalRuntimeMode runtimeMode;
  final List<String> includedRoots;
  final List<String> excludedPaths;
  final String? appVersion;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'format': format,
      'version': version,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'instanceName': ?instanceName,
      'tag': tag,
      if (commitSha != null && commitSha!.trim().isNotEmpty)
        'commitSha': commitSha!.trim(),
      'runtimeMode': runtimeMode.name,
      'includedRoots': includedRoots,
      'excludedPaths': excludedPaths,
      if (appVersion != null && appVersion!.trim().isNotEmpty)
        'appVersion': appVersion!.trim(),
    };
  }

  factory LocalInstanceArchiveManifest.fromJson(Map<String, dynamic> json) {
    final format = json['format'];
    final version = json['version'];
    if (format != localInstanceArchiveFormat) {
      throw const LocalInstanceArchiveException('不是 OlivOS Companion 实例数据包');
    }
    if (version is! int || version <= 0) {
      throw const LocalInstanceArchiveException('数据包清单版本无效');
    }
    if (version != localInstanceArchiveVersion) {
      throw LocalInstanceArchiveException(
        '不支持的数据包版本：$version（当前支持 $localInstanceArchiveVersion）',
      );
    }
    final rawCreatedAt = json['createdAt'];
    DateTime createdAt;
    if (rawCreatedAt is String) {
      final parsed = DateTime.tryParse(rawCreatedAt);
      if (parsed == null) {
        throw const LocalInstanceArchiveException('数据包创建时间无效');
      }
      createdAt = parsed.toUtc();
    } else {
      createdAt = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    }
    final rawName = json['instanceName'];
    final instanceName = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : null;
    final rawTag = json['tag'];
    final tag = rawTag is String ? rawTag.trim() : '';
    final rawCommitSha = json['commitSha'];
    final commitSha = rawCommitSha is String && rawCommitSha.trim().isNotEmpty
        ? rawCommitSha.trim()
        : null;
    final runtimeMode = LocalRuntimeMode.parse(json['runtimeMode']);
    List<String> readStringList(Object? value, List<String> fallback) {
      if (value is! List) return fallback;
      final result = <String>[];
      for (final item in value) {
        if (item is String && item.trim().isNotEmpty) {
          result.add(item.trim());
        }
      }
      return result;
    }

    final rawAppVersion = json['appVersion'];
    return LocalInstanceArchiveManifest(
      format: localInstanceArchiveFormat,
      version: version,
      createdAt: createdAt,
      instanceName: instanceName,
      tag: tag,
      commitSha: commitSha,
      runtimeMode: runtimeMode,
      includedRoots: readStringList(
        json['includedRoots'],
        localInstanceArchiveRoots,
      ),
      excludedPaths: readStringList(
        json['excludedPaths'],
        localInstanceArchiveExcludedPaths,
      ),
      appVersion: rawAppVersion is String && rawAppVersion.trim().isNotEmpty
          ? rawAppVersion.trim()
          : null,
    );
  }
}

class LocalInstanceArchiveInfo {
  const LocalInstanceArchiveInfo({
    required this.archivePath,
    required this.manifest,
    required this.fileCount,
    required this.totalBytes,
    required this.skippedCount,
    required this.files,
  });

  final String archivePath;
  final LocalInstanceArchiveManifest manifest;
  final int fileCount;
  final int totalBytes;
  final int skippedCount;
  final List<String> files;
}

class LocalInstanceArchiveExportResult {
  const LocalInstanceArchiveExportResult({
    required this.destinationPath,
    required this.manifest,
    required this.fileCount,
    required this.totalBytes,
    required this.skippedCount,
  });

  final String destinationPath;
  final LocalInstanceArchiveManifest manifest;
  final int fileCount;
  final int totalBytes;
  final int skippedCount;
}

class LocalInstanceArchiveScan {
  const LocalInstanceArchiveScan({
    required this.manifest,
    required this.fileCount,
    required this.totalBytes,
    required this.skippedCount,
    required this.files,
  });

  final LocalInstanceArchiveManifest manifest;
  final int fileCount;
  final int totalBytes;
  final int skippedCount;
  final List<String> files;
}

class LocalInstanceDataArchive {
  const LocalInstanceDataArchive();

  /// Exports the runtime data (`conf`, `plugin`, `data`) of a local instance.
  Future<LocalInstanceArchiveExportResult> exportInstanceData({
    required InstanceProfile profile,
    required String destinationPath,
    String? appVersion,
    ArchiveProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final config = profile.local;
    if (!profile.isLocal || config == null) {
      throw const LocalInstanceArchiveException('只能导出本地实例的运行数据');
    }
    final paths = LocalInstancePaths(config);
    final dataDirectory = Directory(paths.dataDirectory);
    if (!await dataDirectory.exists()) {
      throw const LocalInstanceArchiveException('实例数据目录不存在');
    }
    final collected = await _collectInstanceExportEntries(
      dataDirectory,
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    final now = DateTime.now().toUtc();
    final manifest = LocalInstanceArchiveManifest(
      format: localInstanceArchiveFormat,
      version: localInstanceArchiveVersion,
      createdAt: now,
      instanceName: profile.name.trim().isEmpty ? null : profile.name.trim(),
      tag: config.tag,
      commitSha: config.commitSha,
      runtimeMode: config.runtimeMode,
      includedRoots: localInstanceArchiveRoots,
      excludedPaths: localInstanceArchiveExcludedPaths,
      appVersion: appVersion,
    );
    final manifestBytes = utf8.encode(jsonEncode(manifest.toJson()));
    final totalBytes = collected.files.fold<int>(
      0,
      (sum, entry) => sum + entry.size,
    );
    final totalEntries = collected.entries.length + 1;
    var processedEntries = 0;
    var processedBytes = 0;
    final normalizedDestination = p.normalize(p.absolute(destinationPath));
    await Directory(p.dirname(normalizedDestination)).create(recursive: true);
    final temporary = File(
      p.join(
        p.dirname(normalizedDestination),
        '.${p.basename(normalizedDestination)}.tmp-$pid-${now.microsecondsSinceEpoch}',
      ),
    );
    try {
      final output = OutputFileStream(temporary.path, bufferSize: 1024 * 1024);
      final encoder = ZipEncoder(streamed: true);
      var encoderFinished = false;
      try {
        encoder.startEncode(output);
        final manifestEntry = ArchiveFile.bytes(
          localInstanceArchiveManifestName,
          manifestBytes,
        )..lastModTime = now.millisecondsSinceEpoch ~/ 1000;
        encoder.add(manifestEntry);
        processedEntries++;
        onProgress?.call(
          processedEntries,
          totalEntries,
          processedBytes,
          totalBytes,
          localInstanceArchiveManifestName,
        );
        await Future<void>.delayed(Duration.zero);
        for (final entry in collected.entries) {
          cancellation?.throwIfCancelled();
          final timestamp =
              entry.modifiedAt.modified.millisecondsSinceEpoch ~/ 1000;
          if (entry.isDirectory) {
            final archiveEntry = ArchiveFile.directory(entry.archiveName)
              ..lastModTime = timestamp;
            encoder.add(archiveEntry);
          } else {
            final file = entry.file!;
            final ArchiveFile archiveEntry;
            if (entry.size == 0) {
              archiveEntry = ArchiveFile.bytes(entry.archiveName, const []);
            } else {
              archiveEntry = ArchiveFile.stream(
                entry.archiveName,
                InputFileStream(file.path),
              );
            }
            archiveEntry.lastModTime = timestamp;
            encoder.add(archiveEntry);
            processedBytes += entry.size;
          }
          processedEntries++;
          onProgress?.call(
            processedEntries,
            totalEntries,
            processedBytes,
            totalBytes,
            entry.archiveName,
          );
          await Future<void>.delayed(Duration.zero);
        }
        cancellation?.throwIfCancelled();
        encoder.endEncode();
        encoderFinished = true;
      } finally {
        if (!encoderFinished) {
          // OutputFileStream close still flushes buffered bytes; the temp file
          // is removed below on failure.
        }
        await output.close();
      }
      cancellation?.throwIfCancelled();
      await _replaceFile(temporary, normalizedDestination);
      return LocalInstanceArchiveExportResult(
        destinationPath: normalizedDestination,
        manifest: manifest,
        fileCount: collected.files.length,
        totalBytes: totalBytes,
        skippedCount: collected.skippedCount,
      );
    } on LocalInstanceCancelledException {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      rethrow;
    } catch (error) {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      if (error is LocalInstanceArchiveException) rethrow;
      throw LocalInstanceArchiveException('导出运行数据失败：$error');
    }
  }

  Future<LocalInstanceArchiveInfo> inspectArchive({
    required String archivePath,
    LocalInstanceArchiveLimits limits = const LocalInstanceArchiveLimits(),
  }) async {
    final normalized = p.normalize(p.absolute(archivePath));
    final scan = await _scanArchive(
      archivePath: normalized,
      limits: limits,
      onProgress: null,
    );
    return LocalInstanceArchiveInfo(
      archivePath: normalized,
      manifest: scan.manifest,
      fileCount: scan.fileCount,
      totalBytes: scan.totalBytes,
      skippedCount: scan.skippedCount,
      files: scan.files,
    );
  }

  /// Extracts validated runtime files from [archivePath] into
  /// [destinationDirectory].
  Future<void> extractArchiveData({
    required String archivePath,
    required String destinationDirectory,
    LocalInstanceArchiveLimits limits = const LocalInstanceArchiveLimits(),
    ArchiveProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final normalizedArchive = p.normalize(p.absolute(archivePath));
    final scan = await _scanArchive(
      archivePath: normalizedArchive,
      limits: limits,
      onProgress: null,
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    final destination = Directory(
      p.normalize(p.absolute(destinationDirectory)),
    );
    await destination.create(recursive: true);
    final totalEntries = scan.extractEntries.length;
    final totalBytes = scan.totalBytes;
    var processedEntries = 0;
    var processedBytes = 0;
    InputFileStream? input;
    try {
      input = InputFileStream(normalizedArchive);
      final archive = ZipDecoder().decodeStream(input, verify: true);
      for (final entry in archive) {
        cancellation?.throwIfCancelled();
        final normalizedName = _normalizeArchiveEntryName(entry.name);
        if (normalizedName == localInstanceArchiveManifestName) continue;
        if (!_isAllowedImportPath(normalizedName, entry.isDirectory)) continue;
        if (_isSkippedImportPath(normalizedName)) continue;
        final targetPath = p.joinAll(<String>[
          destination.path,
          ...normalizedName.split('/'),
        ]);
        if (!p.isWithin(destination.path, targetPath) &&
            !p.equals(destination.path, targetPath)) {
          throw const LocalInstanceArchiveException('压缩包包含不安全的路径');
        }
        if (entry.isDirectory) {
          await Directory(targetPath).create(recursive: true);
        } else {
          final file = File(targetPath);
          await file.parent.create(recursive: true);
          final bytes = entry.content;
          final received = bytes.length;
          if (received > limits.maxSingleEntryBytes) {
            throw const LocalInstanceArchiveException('压缩包内单个文件过大');
          }
          processedBytes += received;
          await file.writeAsBytes(bytes, flush: true);
        }
        processedEntries++;
        onProgress?.call(
          processedEntries,
          totalEntries,
          processedBytes,
          totalBytes,
          normalizedName,
        );
        await Future<void>.delayed(Duration.zero);
      }
    } on LocalInstanceCancelledException {
      rethrow;
    } on LocalInstanceArchiveException {
      rethrow;
    } catch (error) {
      throw LocalInstanceArchiveException('解压数据包失败：$error');
    } finally {
      try {
        await input?.close();
      } catch (_) {
        // Ignore close failures.
      }
    }
  }

  /// Streams a directory tree into a zip archive without a manifest.
  Future<void> writeDirectoryZip({
    required String sourceDirectory,
    required String destinationPath,
    ArchiveProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final source = Directory(p.normalize(p.absolute(sourceDirectory)));
    if (!await source.exists()) {
      throw const LocalInstanceArchiveException('目录不存在');
    }
    final entries = <_CollectedEntry>[];
    await _walkDirectoryForZip(
      root: source,
      directory: source,
      relativePrefix: '',
      entries: entries,
      onSkip: () {},
      allowPath: (_) => true,
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    final totalBytes = entries
        .where((entry) => !entry.isDirectory)
        .fold<int>(0, (sum, entry) => sum + entry.size);
    final totalEntries = entries.length;
    var processedEntries = 0;
    var processedBytes = 0;
    final normalizedDestination = p.normalize(p.absolute(destinationPath));
    await Directory(p.dirname(normalizedDestination)).create(recursive: true);
    final temporary = File(
      p.join(
        p.dirname(normalizedDestination),
        '.${p.basename(normalizedDestination)}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      final output = OutputFileStream(temporary.path, bufferSize: 1024 * 1024);
      final encoder = ZipEncoder(streamed: true);
      try {
        encoder.startEncode(output);
        for (final entry in entries) {
          cancellation?.throwIfCancelled();
          final timestamp =
              entry.modifiedAt.modified.millisecondsSinceEpoch ~/ 1000;
          if (entry.isDirectory) {
            encoder.add(
              ArchiveFile.directory(entry.archiveName)..lastModTime = timestamp,
            );
          } else if (entry.size == 0) {
            encoder.add(
              ArchiveFile.bytes(entry.archiveName, const [])
                ..lastModTime = timestamp,
            );
          } else {
            encoder.add(
              ArchiveFile.stream(
                entry.archiveName,
                InputFileStream(entry.file!.path),
              )..lastModTime = timestamp,
            );
            processedBytes += entry.size;
          }
          processedEntries++;
          onProgress?.call(
            processedEntries,
            totalEntries,
            processedBytes,
            totalBytes,
            entry.archiveName,
          );
          await Future<void>.delayed(Duration.zero);
        }
        cancellation?.throwIfCancelled();
        encoder.endEncode();
      } finally {
        await output.close();
      }
      cancellation?.throwIfCancelled();
      await _replaceFile(temporary, normalizedDestination);
    } on LocalInstanceCancelledException {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      rethrow;
    } catch (error) {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      if (error is LocalInstanceArchiveException) rethrow;
      throw LocalInstanceArchiveException('压缩目录失败：$error');
    }
  }

  Future<_ArchiveScanInternal> _scanArchive({
    required String archivePath,
    required LocalInstanceArchiveLimits limits,
    required ArchiveProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final file = File(archivePath);
    if (!await file.exists()) {
      throw const LocalInstanceArchiveException('数据包文件不存在');
    }
    final length = await file.length();
    if (length <= 0) {
      throw const LocalInstanceArchiveException('数据包为空或已损坏');
    }
    if (length > limits.maxArchiveBytes) {
      throw const LocalInstanceArchiveException('数据包过大，无法导入');
    }
    InputFileStream? input;
    try {
      input = InputFileStream(archivePath);
      final decoder = ZipDecoder();
      final archive = decoder.decodeStream(input, verify: true);
      final headerSeen = <String>{};
      for (final header in decoder.directory.fileHeaders) {
        cancellation?.throwIfCancelled();
        final normalizedHeaderName = _normalizeArchiveEntryName(
          header.filename,
        );
        if (normalizedHeaderName.isEmpty) {
          throw const LocalInstanceArchiveException('压缩包包含空路径条目');
        }
        if (!headerSeen.add(normalizedHeaderName.toLowerCase())) {
          throw LocalInstanceArchiveException(
            '压缩包包含重复条目：$normalizedHeaderName',
          );
        }
        final entryMode = (header.externalFileAttributes >> 16) & 0xffff;
        if ((header.versionMadeBy >> 8) == 3 &&
            (entryMode & 0xf000) == 0xa000) {
          throw const LocalInstanceArchiveException('压缩包包含不支持的符号链接');
        }
      }
      LocalInstanceArchiveManifest? manifest;
      final seen = <String>{};
      final files = <String>[];
      final extractEntries = <String>[];
      var fileCount = 0;
      var totalBytes = 0;
      var skippedCount = 0;
      var inspectedFileCount = 0;
      var inspectedTotalBytes = 0;
      for (final entry in archive) {
        cancellation?.throwIfCancelled();
        final rawName = entry.name;
        final normalizedName = _normalizeArchiveEntryName(rawName);
        final isDirectory = entry.isDirectory;
        if (normalizedName.isEmpty) {
          throw const LocalInstanceArchiveException('压缩包包含空路径条目');
        }
        if (entry.isSymbolicLink) {
          throw const LocalInstanceArchiveException('压缩包包含不支持的符号链接');
        }
        final key = normalizedName.toLowerCase();
        if (!seen.add(key)) {
          throw LocalInstanceArchiveException('压缩包包含重复条目：$normalizedName');
        }
        if (normalizedName == localInstanceArchiveManifestName) {
          if (isDirectory) {
            throw const LocalInstanceArchiveException('数据包清单格式无效');
          }
          if (manifest != null) {
            throw const LocalInstanceArchiveException('数据包包含重复清单');
          }
          if (entry.size > 1024 * 1024) {
            throw const LocalInstanceArchiveException('数据包清单过大');
          }
          final bytes = entry.content;
          final decoded = jsonDecode(utf8.decode(bytes));
          if (decoded is! Map) {
            throw const LocalInstanceArchiveException('数据包清单格式无效');
          }
          try {
            manifest = LocalInstanceArchiveManifest.fromJson(
              Map<String, dynamic>.from(decoded),
            );
          } on LocalInstanceArchiveException {
            rethrow;
          } catch (error) {
            throw LocalInstanceArchiveException('数据包清单格式无效：$error');
          }
          continue;
        }
        if (!_isAllowedImportPath(normalizedName, isDirectory)) {
          throw LocalInstanceArchiveException('数据包包含不支持的路径：$normalizedName');
        }
        if (!isDirectory) {
          inspectedFileCount++;
          if (inspectedFileCount > limits.maxFileCount) {
            throw const LocalInstanceArchiveException('数据包文件数量超出限制');
          }
          final size = entry.size;
          if (size < 0 || size > limits.maxSingleEntryBytes) {
            throw const LocalInstanceArchiveException('数据包内单个文件过大');
          }
          inspectedTotalBytes += size;
          if (inspectedTotalBytes > limits.maxExtractedBytes) {
            throw const LocalInstanceArchiveException('数据包解压后体积超出限制');
          }
        }
        if (_isSkippedImportPath(normalizedName)) {
          skippedCount++;
          continue;
        }
        if (!isDirectory) {
          fileCount++;
          totalBytes += entry.size;
          files.add(normalizedName);
        }
        extractEntries.add(normalizedName);
      }
      if (manifest == null) {
        throw const LocalInstanceArchiveException('数据包缺少实例数据清单');
      }
      return _ArchiveScanInternal(
        manifest: manifest,
        fileCount: fileCount,
        totalBytes: totalBytes,
        skippedCount: skippedCount,
        files: files,
        extractEntries: extractEntries,
      );
    } on LocalInstanceCancelledException {
      rethrow;
    } on LocalInstanceArchiveException {
      rethrow;
    } catch (error) {
      throw LocalInstanceArchiveException('不是有效的数据包：$error');
    } finally {
      try {
        await input?.close();
      } catch (_) {
        // Ignore close failures.
      }
    }
  }

  Future<_CollectedExport> _collectInstanceExportEntries(
    Directory dataDirectory, {
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final entries = <_CollectedEntry>[];
    final files = <_CollectedEntry>[];
    var skippedCount = 0;
    for (final rootName in localInstanceArchiveRoots) {
      cancellation?.throwIfCancelled();
      final rootType = await FileSystemEntity.type(
        p.join(dataDirectory.path, rootName),
        followLinks: false,
      );
      if (rootType == FileSystemEntityType.notFound) continue;
      if (rootType == FileSystemEntityType.directory) {
        entries.add(
          _CollectedEntry.directory(
            '$rootName/',
            await FileStat.stat(p.join(dataDirectory.path, rootName)),
          ),
        );
        await _walkInstanceData(
          root: dataDirectory,
          directory: Directory(p.join(dataDirectory.path, rootName)),
          relativePrefix: rootName,
          entries: entries,
          files: files,
          onSkip: () => skippedCount++,
          cancellation: cancellation,
        );
      }
    }
    entries.sort((a, b) => a.archiveName.compareTo(b.archiveName));
    return _CollectedExport(
      files: files,
      entries: entries,
      skippedCount: skippedCount,
    );
  }

  Future<void> _walkInstanceData({
    required Directory root,
    required Directory directory,
    required String relativePrefix,
    required List<_CollectedEntry> entries,
    required List<_CollectedEntry> files,
    required void Function() onSkip,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    List<FileSystemEntity> children;
    try {
      children = await directory.list(followLinks: false).toList();
    } catch (error) {
      throw LocalInstanceArchiveException('读取实例数据失败：$error');
    }
    children.sort((a, b) => a.path.compareTo(b.path));
    for (final entity in children) {
      cancellation?.throwIfCancelled();
      final name = p.basename(entity.path);
      final relative = '$relativePrefix/$name';
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type == FileSystemEntityType.link) {
        onSkip();
        continue;
      }
      if (type == FileSystemEntityType.directory) {
        if (!_isAllowedExportDirectory(relative)) {
          onSkip();
          continue;
        }
        final stat = await FileStat.stat(entity.path);
        entries.add(_CollectedEntry.directory('$relative/', stat));
        await _walkInstanceData(
          root: root,
          directory: Directory(entity.path),
          relativePrefix: relative,
          entries: entries,
          files: files,
          onSkip: onSkip,
          cancellation: cancellation,
        );
      } else if (type == FileSystemEntityType.file) {
        if (!_isAllowedExportFile(relative)) {
          onSkip();
          continue;
        }
        final stat = await FileStat.stat(entity.path);
        final entry = _CollectedEntry.file(
          relative,
          File(entity.path),
          stat.size,
          stat,
        );
        entries.add(entry);
        files.add(entry);
      } else {
        onSkip();
      }
    }
  }

  Future<void> _walkDirectoryForZip({
    required Directory root,
    required Directory directory,
    required String relativePrefix,
    required List<_CollectedEntry> entries,
    required void Function() onSkip,
    required bool Function(String relativePath) allowPath,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    List<FileSystemEntity> children;
    try {
      children = await directory.list(followLinks: false).toList();
    } catch (error) {
      throw LocalInstanceArchiveException('读取目录失败：$error');
    }
    children.sort((a, b) => a.path.compareTo(b.path));
    for (final entity in children) {
      cancellation?.throwIfCancelled();
      final name = p.basename(entity.path);
      final relative = relativePrefix.isEmpty ? name : '$relativePrefix/$name';
      if (!allowPath(relative)) continue;
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type == FileSystemEntityType.link) {
        onSkip();
        continue;
      }
      if (type == FileSystemEntityType.directory) {
        final stat = await FileStat.stat(entity.path);
        entries.add(_CollectedEntry.directory('$relative/', stat));
        await _walkDirectoryForZip(
          root: root,
          directory: Directory(entity.path),
          relativePrefix: relative,
          entries: entries,
          onSkip: onSkip,
          allowPath: allowPath,
          cancellation: cancellation,
        );
      } else if (type == FileSystemEntityType.file) {
        final stat = await FileStat.stat(entity.path);
        entries.add(
          _CollectedEntry.file(relative, File(entity.path), stat.size, stat),
        );
      } else {
        onSkip();
      }
    }
  }

  Future<void> _replaceFile(File temporary, String destinationPath) async {
    try {
      await temporary.rename(destinationPath);
    } catch (_) {
      final existing = File(destinationPath);
      if (await existing.exists()) {
        await existing.delete();
      }
      await temporary.rename(destinationPath);
    }
  }
}

class _ArchiveScanInternal {
  const _ArchiveScanInternal({
    required this.manifest,
    required this.fileCount,
    required this.totalBytes,
    required this.skippedCount,
    required this.files,
    required this.extractEntries,
  });

  final LocalInstanceArchiveManifest manifest;
  final int fileCount;
  final int totalBytes;
  final int skippedCount;
  final List<String> files;
  final List<String> extractEntries;
}

class _CollectedExport {
  const _CollectedExport({
    required this.files,
    required this.entries,
    required this.skippedCount,
  });

  final List<_CollectedEntry> files;
  final List<_CollectedEntry> entries;
  final int skippedCount;
}

class _CollectedEntry {
  const _CollectedEntry.file(
    this.archiveName,
    this.file,
    this.size,
    this.modifiedAt,
  ) : isDirectory = false;

  const _CollectedEntry.directory(this.archiveName, this.modifiedAt)
    : file = null,
      size = 0,
      isDirectory = true;

  final String archiveName;
  final File? file;
  final int size;
  final FileStat modifiedAt;
  final bool isDirectory;
}

String _normalizeArchiveEntryName(String rawName) {
  if (rawName.isEmpty) return '';
  if (rawName.contains('\u0000')) {
    throw const LocalInstanceArchiveException('压缩包包含非法路径');
  }
  var name = rawName.replaceAll('\\', '/');
  if (name.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(name)) {
    throw const LocalInstanceArchiveException('压缩包包含绝对路径');
  }
  while (name.endsWith('/')) {
    name = name.substring(0, name.length - 1);
  }
  final segments = name.split('/');
  final cleaned = <String>[];
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw const LocalInstanceArchiveException('压缩包包含不安全的路径');
    }
    if (RegExp(r'[\x00-\x1f]').hasMatch(segment)) {
      throw const LocalInstanceArchiveException('压缩包包含非法路径字符');
    }
    cleaned.add(segment);
  }
  return cleaned.join('/');
}

bool _isAllowedExportDirectory(String relative) {
  final segments = relative.split('/');
  if (segments.isEmpty) return false;
  final top = segments.first;
  if (!localInstanceArchiveRoots.contains(top)) return false;
  if (segments.any((segment) => segment.startsWith('_MEI'))) return false;
  if (top == 'plugin') {
    if (segments.length == 1) return true;
    return const {'app', 'conf', 'data'}.contains(segments[1]);
  }
  return true;
}

bool _isAllowedExportFile(String relative) {
  final segments = relative.split('/');
  if (segments.length < 2) return false;
  if (!_isAllowedExportDirectory(
    segments.sublist(0, segments.length - 1).join('/'),
  )) {
    return false;
  }
  final top = segments.first;
  if (top == 'plugin' &&
      (segments.length < 3 ||
          !const {'app', 'conf', 'data'}.contains(segments[1]))) {
    return false;
  }
  if (relative == 'conf/webui_auth.json' ||
      relative == 'conf/webui_token.txt' ||
      relative == 'data/webui/listen.json') {
    return false;
  }
  final base = segments.last;
  if (base.startsWith('_MEI')) return false;
  if (base.endsWith('.tmp') ||
      base.endsWith('.lock') ||
      base.startsWith('.tmp-') ||
      base.startsWith('.download-')) {
    return false;
  }
  return true;
}

bool _isAllowedImportPath(String normalized, bool isDirectory) {
  final segments = normalized.split('/');
  if (segments.isEmpty) return false;
  final top = segments.first;
  if (!localInstanceArchiveRoots.contains(top)) return false;
  if (top == 'plugin') {
    if (segments.length == 1) return isDirectory;
    if (!const {'app', 'conf', 'data'}.contains(segments[1])) return false;
    if (segments.length == 2) return isDirectory;
    return true;
  }
  if (segments.length == 1) return isDirectory;
  return true;
}

bool _isSkippedImportPath(String normalized) {
  final segments = normalized.split('/');
  if (segments.any((segment) => segment.startsWith('_MEI'))) return true;
  if (normalized == 'conf/webui_auth.json' ||
      normalized == 'conf/webui_token.txt' ||
      normalized == 'data/webui/listen.json') {
    return true;
  }
  final base = segments.last;
  if (base.endsWith('.tmp') ||
      base.endsWith('.lock') ||
      base.startsWith('.tmp-') ||
      base.startsWith('.download-')) {
    return true;
  }
  return false;
}
