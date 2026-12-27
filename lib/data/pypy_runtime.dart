import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../models/instance_profile.dart';
import 'local_environment.dart';

/// Bundled PyPy dependency manifest asset path.
const pypyManifestAssetPath = 'assets/pypy/manifest.json';

/// Raised when PyPy manifest/assets are invalid or unsupported on a platform.
class PypyAssetException implements Exception {
  const PypyAssetException(this.message);

  final String message;

  @override
  String toString() => 'PypyAssetException: $message';
}

/// Maps the current desktop platform/ABI to a PyPy manifest platform key.
String pypyPlatformKey({
  required bool isWindows,
  required bool isMacOS,
  required Abi abi,
}) {
  if (isWindows && !isMacOS && abi == Abi.windowsX64) {
    return 'windows-x64';
  }
  if (!isWindows && !isMacOS && abi == Abi.linuxX64) {
    return 'linux-x64';
  }
  throw PypyAssetException('PyPy 运行时不支持当前平台: $abi');
}

class PypyRuntimePlatform {
  const PypyRuntimePlatform({
    required this.url,
    required this.sha256,
    required this.size,
    required this.archive,
    required this.topDir,
    required this.python,
  });

  final Uri url;
  final String sha256;
  final int size;
  final String archive;
  final String topDir;
  final String python;

  factory PypyRuntimePlatform.fromJson(
    Map<String, dynamic> json,
    String context,
  ) {
    final urlRaw = _requireString(json, 'url', context);
    final url = Uri.tryParse(urlRaw);
    if (url == null || !url.hasScheme) {
      throw PypyAssetException('$context.url is invalid');
    }
    return PypyRuntimePlatform(
      url: url,
      sha256: _requireString(json, 'sha256', context).toLowerCase(),
      size: _requireInt(json, 'size', context),
      archive: _requireString(json, 'archive', context),
      topDir: _requireString(json, 'topDir', context),
      python: _requireString(json, 'python', context),
    );
  }
}

class PypyWheelhouseFile {
  const PypyWheelhouseFile({
    required this.package,
    required this.version,
    required this.file,
    required this.sha256,
  });

  final String package;
  final String version;
  final String file;
  final String sha256;

  factory PypyWheelhouseFile.fromJson(
    Map<String, dynamic> json,
    String context,
  ) {
    return PypyWheelhouseFile(
      package: _requireString(json, 'package', context),
      version: _requireString(json, 'version', context),
      file: _requireString(json, 'file', context),
      sha256: _requireString(json, 'sha256', context).toLowerCase(),
    );
  }
}

class PypyWheelhousePlatform {
  const PypyWheelhousePlatform({required this.dir, required this.files});

  final String dir;
  final List<PypyWheelhouseFile> files;

  factory PypyWheelhousePlatform.fromJson(
    Map<String, dynamic> json,
    String context,
  ) {
    final filesRaw = json['files'];
    if (filesRaw is! List) {
      throw PypyAssetException('$context.files must be a list');
    }
    final files = <PypyWheelhouseFile>[];
    for (var index = 0; index < filesRaw.length; index++) {
      final raw = filesRaw[index];
      if (raw is! Map) {
        throw PypyAssetException('$context.files[$index] must be an object');
      }
      files.add(
        PypyWheelhouseFile.fromJson(
          Map<String, dynamic>.from(raw),
          '$context.files[$index]',
        ),
      );
    }
    return PypyWheelhousePlatform(
      dir: _requireString(json, 'dir', context),
      files: files,
    );
  }
}

class PypyWheelhouseArchive {
  const PypyWheelhouseArchive({
    required this.archive,
    required this.url,
    required this.size,
    required this.sha256,
    required this.platforms,
  });

  final String archive;
  final Uri url;
  final int size;
  final String sha256;
  final Map<String, PypyWheelhousePlatform> platforms;

  factory PypyWheelhouseArchive.fromJson(Map<String, dynamic> json) {
    const context = 'wheelhouse';
    final urlRaw = _requireString(json, 'url', context);
    final url = Uri.tryParse(urlRaw);
    if (url == null || !url.hasScheme) {
      throw const PypyAssetException('wheelhouse.url is invalid');
    }
    final platformsRaw = json['platforms'];
    if (platformsRaw is! Map) {
      throw const PypyAssetException('wheelhouse.platforms must be an object');
    }
    final platforms = <String, PypyWheelhousePlatform>{};
    for (final entry in platformsRaw.entries) {
      if (entry.value is! Map) {
        throw PypyAssetException(
          'wheelhouse.platforms.${entry.key} must be an object',
        );
      }
      platforms[entry.key.toString()] = PypyWheelhousePlatform.fromJson(
        Map<String, dynamic>.from(entry.value as Map),
        'wheelhouse.platforms.${entry.key}',
      );
    }
    return PypyWheelhouseArchive(
      archive: _requireString(json, 'archive', context),
      url: url,
      size: _requireInt(json, 'size', context),
      sha256: _requireString(json, 'sha256', context).toLowerCase(),
      platforms: platforms,
    );
  }
}

class PypySupplement {
  const PypySupplement({required this.requirement, required this.noDeps});

  final String requirement;
  final bool noDeps;

  factory PypySupplement.fromJson(Map<String, dynamic> json, String context) {
    return PypySupplement(
      requirement: _requireString(json, 'requirement', context),
      noDeps: json['noDeps'] == true,
    );
  }
}

class PypyCompatAsset {
  const PypyCompatAsset({required this.asset, required this.sha256});

  final String asset;
  final String sha256;

  factory PypyCompatAsset.fromJson(Map<String, dynamic> json) {
    return PypyCompatAsset(
      asset: _requireString(json, 'asset', 'compat'),
      sha256: _requireString(json, 'sha256', 'compat').toLowerCase(),
    );
  }
}

class PypyManifest {
  const PypyManifest({
    required this.schema,
    required this.pypyVersion,
    required this.pythonVersion,
    required this.abi,
    required this.runtimePlatforms,
    required this.wheelhouse,
    required this.supplements,
    required this.compat,
    required this.environment,
  });

  final int schema;
  final String pypyVersion;
  final String pythonVersion;
  final String abi;
  final Map<String, PypyRuntimePlatform> runtimePlatforms;
  final PypyWheelhouseArchive wheelhouse;
  final List<PypySupplement> supplements;
  final PypyCompatAsset compat;
  final Map<String, String> environment;

  /// Stable marker used in `.deps.json` to detect manifest changes.
  String get versionLabel => '$pypyVersion-$pythonVersion-$abi';

  factory PypyManifest.fromJson(Map<String, dynamic> json) {
    final runtimeRaw = json['runtime'];
    if (runtimeRaw is! Map) {
      throw const PypyAssetException('runtime must be an object');
    }
    final runtime = Map<String, dynamic>.from(runtimeRaw);
    final platformsRaw = runtime['platforms'];
    if (platformsRaw is! Map) {
      throw const PypyAssetException('runtime.platforms must be an object');
    }
    final runtimePlatforms = <String, PypyRuntimePlatform>{};
    for (final entry in platformsRaw.entries) {
      if (entry.value is! Map) {
        throw PypyAssetException(
          'runtime.platforms.${entry.key} must be an object',
        );
      }
      runtimePlatforms[entry.key.toString()] = PypyRuntimePlatform.fromJson(
        Map<String, dynamic>.from(entry.value as Map),
        'runtime.platforms.${entry.key}',
      );
    }
    final wheelhouseRaw = json['wheelhouse'];
    if (wheelhouseRaw is! Map) {
      throw const PypyAssetException('wheelhouse must be an object');
    }
    final supplementsRaw = json['supplements'];
    if (supplementsRaw is! List) {
      throw const PypyAssetException('supplements must be a list');
    }
    final supplements = <PypySupplement>[];
    for (var index = 0; index < supplementsRaw.length; index++) {
      final raw = supplementsRaw[index];
      if (raw is! Map) {
        throw PypyAssetException('supplements[$index] must be an object');
      }
      supplements.add(
        PypySupplement.fromJson(
          Map<String, dynamic>.from(raw),
          'supplements[$index]',
        ),
      );
    }
    final compatRaw = json['compat'];
    if (compatRaw is! Map) {
      throw const PypyAssetException('compat must be an object');
    }
    final envRaw = json['env'];
    final environment = <String, String>{};
    if (envRaw != null) {
      if (envRaw is! Map) {
        throw const PypyAssetException('env must be an object');
      }
      for (final entry in envRaw.entries) {
        if (entry.value is! String) {
          throw PypyAssetException('env.${entry.key} must be a string');
        }
        environment[entry.key.toString()] = entry.value as String;
      }
    }
    return PypyManifest(
      schema: _requireInt(json, 'schema', 'manifest'),
      pypyVersion: _requireString(runtime, 'pypyVersion', 'runtime'),
      pythonVersion: _requireString(runtime, 'pythonVersion', 'runtime'),
      abi: _requireString(runtime, 'abi', 'runtime'),
      runtimePlatforms: runtimePlatforms,
      wheelhouse: PypyWheelhouseArchive.fromJson(
        Map<String, dynamic>.from(wheelhouseRaw),
      ),
      supplements: supplements,
      compat: PypyCompatAsset.fromJson(Map<String, dynamic>.from(compatRaw)),
      environment: environment,
    );
  }

  PypyRuntimePlatform runtimePlatformFor(String platformKey) {
    final platform = runtimePlatforms[platformKey];
    if (platform == null) {
      throw PypyAssetException('PyPy 运行时缺少当前平台配置: $platformKey');
    }
    return platform;
  }

  PypyWheelhousePlatform wheelhousePlatformFor(String platformKey) {
    final platform = wheelhouse.platforms[platformKey];
    if (platform == null) {
      throw PypyAssetException('PyPy 依赖包缺少当前平台配置: $platformKey');
    }
    return platform;
  }

  String runtimeDirectoryName(String platformKey) =>
      'pypy-$pypyVersion-$platformKey';
}

String _requireString(Map<String, dynamic> json, String key, String context) {
  final value = json[key];
  if (value is! String || value.trim().isEmpty) {
    throw PypyAssetException('$context.$key must be a non-empty string');
  }
  return value.trim();
}

int _requireInt(Map<String, dynamic> json, String key, String context) {
  final value = json[key];
  if (value is! int || value < 0) {
    throw PypyAssetException('$context.$key must be a non-negative integer');
  }
  return value;
}

Future<Uint8List> loadBundledPypyAssetBytes(
  String asset, {
  AssetBundle? bundle,
}) async {
  final data = await (bundle ?? rootBundle).load(asset);
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Future<PypyManifest> loadBundledPypyManifest({AssetBundle? bundle}) async {
  try {
    final bytes = await loadBundledPypyAssetBytes(
      pypyManifestAssetPath,
      bundle: bundle,
    );
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) {
      throw const PypyAssetException('manifest root must be an object');
    }
    return PypyManifest.fromJson(Map<String, dynamic>.from(decoded));
  } on PypyAssetException {
    rethrow;
  } catch (error) {
    throw PypyAssetException('无法加载 PyPy manifest: $error');
  }
}

String pypyRuntimeRootPath(LocalDirectories directories) =>
    p.join(directories.runtimes.path, 'pypy');

String pypyRuntimeExecutablePath(
  LocalDirectories directories,
  PypyManifest manifest,
  String platformKey,
) {
  final platform = manifest.runtimePlatformFor(platformKey);
  return p.join(
    pypyRuntimeRootPath(directories),
    manifest.runtimeDirectoryName(platformKey),
    platform.python,
  );
}

String pypyCompatDirectoryPath(
  LocalDirectories directories,
  PypyManifest manifest,
) {
  return p.join(
    directories.runtimes.path,
    'pypy-compat',
    manifest.compat.sha256,
  );
}

String pypyWheelhouseCacheRootPath(
  LocalDirectories directories,
  PypyManifest manifest,
) {
  return p.join(
    directories.cache.path,
    'pypy-wheelhouse',
    manifest.wheelhouse.sha256,
  );
}

String pypyWheelhouseDirectoryPath(
  LocalDirectories directories,
  PypyManifest manifest,
  String platformKey,
) {
  final platform = manifest.wheelhousePlatformFor(platformKey);
  return p.join(
    pypyWheelhouseCacheRootPath(directories, manifest),
    platform.dir,
  );
}

String pypyWheelhouseArchivePath(
  LocalDirectories directories,
  PypyManifest manifest,
) {
  return p.join(
    pypyWheelhouseCacheRootPath(directories, manifest),
    manifest.wheelhouse.archive,
  );
}

/// Whether the existing instance venv was created from a PyPy interpreter.
Future<bool> venvUsesPypy(LocalInstancePaths paths) async {
  final configFile = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
  try {
    if (!await configFile.exists()) return false;
    final content = await configFile.readAsString();
    return _pyvenvCfgUsesPypy(content);
  } catch (_) {
    return false;
  }
}

/// Synchronous variant used while initializing dialogs for existing instances.
bool venvUsesPypySync(LocalInstancePaths paths) {
  final configFile = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
  try {
    if (!configFile.existsSync()) return false;
    return _pyvenvCfgUsesPypy(configFile.readAsStringSync());
  } catch (_) {
    return false;
  }
}

bool _pyvenvCfgUsesPypy(String content) {
  final match = RegExp(
    r'^\s*implementation\s*=\s*(.+)$',
    multiLine: true,
  ).firstMatch(content);
  return match?.group(1)?.trim().toLowerCase() == 'pypy';
}

/// Environment overrides injected into PyPy bootstrap and OlivOS processes.
Map<String, String> pypyEnvironmentOverrides({
  required PypyManifest manifest,
  required String compatDirectory,
}) {
  return <String, String>{
    ...manifest.environment,
    'PYTHONPATH': compatDirectory,
  };
}

/// Returns environment overrides when [config] (or its existing venv) is PyPy.
Future<Map<String, String>> pypyInstanceEnvironmentOverrides({
  required LocalInstanceConfig config,
  required LocalInstancePaths paths,
  required LocalDirectories directories,
  Future<PypyManifest> Function()? manifestLoader,
  Future<List<int>> Function(String asset)? assetLoader,
}) async {
  final managedPypy = managedPypyVersion(config.python) != null;
  final detected = managedPypy || await venvUsesPypy(paths);
  if (!detected) return const <String, String>{};
  final manifest = await (manifestLoader ?? loadBundledPypyManifest)();
  final compatDirectory = await ensurePypyCompatExtracted(
    directories: directories,
    manifest: manifest,
    assetLoader: assetLoader,
  );
  return pypyEnvironmentOverrides(
    manifest: manifest,
    compatDirectory: compatDirectory,
  );
}

/// Ensures the bundled PyPy compatibility shims are extracted under runtimes.
Future<String> ensurePypyCompatExtracted({
  required LocalDirectories directories,
  required PypyManifest manifest,
  Future<List<int>> Function(String asset)? assetLoader,
}) async {
  final target = Directory(pypyCompatDirectoryPath(directories, manifest));
  final marker = File(p.join(target.path, '.complete'));
  if (await marker.exists()) return target.path;
  final bytes =
      await (assetLoader ??
          (asset) async =>
              await loadBundledPypyAssetBytes(asset))(manifest.compat.asset);
  final digest = sha256.convert(bytes).toString().toLowerCase();
  if (digest != manifest.compat.sha256.toLowerCase()) {
    throw const PypyAssetException('PyPy 兼容垫片校验失败');
  }
  final parent = target.parent;
  await parent.create(recursive: true);
  final staging = Directory(
    p.join(parent.path, '.tmp-compat-${DateTime.now().microsecondsSinceEpoch}'),
  );
  try {
    await extractPypyZip(
      archiveBytes: bytes,
      targetDirectory: staging,
      expectedTopDirectory: null,
    );
    if (await target.exists()) {
      await target.delete(recursive: true);
    }
    await staging.rename(target.path);
    await marker.writeAsString(digest, flush: true);
    return target.path;
  } finally {
    if (await staging.exists()) {
      try {
        await staging.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }
}

Archive _decodePypyArchive(List<int> archiveBytes, String archiveName) {
  try {
    final lowerName = archiveName.toLowerCase();
    if (lowerName == 'zip' || lowerName.endsWith('.zip')) {
      return ZipDecoder().decodeBytes(archiveBytes);
    }
    final tarBytes = const GZipDecoder().decodeBytes(archiveBytes);
    return TarDecoder().decodeBytes(tarBytes, verify: true);
  } catch (error) {
    throw PypyAssetException('无法解析 PyPy 压缩包 $archiveName: $error');
  }
}

/// Extracts a PyPy runtime archive (`.zip` or `.tar.gz`), stripping [topDir].
Future<void> extractPypyArchive({
  required List<int> archiveBytes,
  required String archiveName,
  required String topDir,
  required Directory targetDirectory,
  required bool isWindows,
}) async {
  final archive = _decodePypyArchive(archiveBytes, archiveName);
  await targetDirectory.create(recursive: true);
  final normalizedTop = topDir.replaceAll('\\', '/');
  var extracted = 0;
  for (final entry in archive) {
    final normalized = entry.name.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.length < 2) continue;
    if (segments.any((segment) => segment == '.' || segment == '..')) {
      throw PypyAssetException('Unsafe archive entry: ${entry.name}');
    }
    if (normalizedTop.isNotEmpty && segments.first != normalizedTop) {
      continue;
    }
    final destinationPath = p.joinAll([
      targetDirectory.path,
      ...segments.skip(1),
    ]);
    if (entry.isSymbolicLink) {
      if (isWindows) continue;
      final target = entry.symbolicLink;
      if (target == null ||
          target.isEmpty ||
          target.startsWith('/') ||
          target.split('/').contains('..')) {
        continue;
      }
      final link = Link(destinationPath);
      await link.parent.create(recursive: true);
      try {
        await link.create(target);
      } on FileSystemException {
        // Ignore duplicate links.
      }
      continue;
    }
    if (entry.isDirectory) {
      await Directory(destinationPath).create(recursive: true);
      continue;
    }
    if (entry.isHardLink) {
      final target = entry.symbolicLink;
      if (target == null) continue;
      final targetSegments = target
          .replaceAll('\\', '/')
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .toList();
      if (targetSegments.length < 2) continue;
      if (normalizedTop.isNotEmpty && targetSegments.first != normalizedTop) {
        continue;
      }
      final targetFile = File(
        p.joinAll([targetDirectory.path, ...targetSegments.skip(1)]),
      );
      if (!await targetFile.exists()) continue;
      final destination = File(destinationPath);
      await destination.parent.create(recursive: true);
      await targetFile.copy(destinationPath);
      extracted++;
      continue;
    }
    final destination = File(destinationPath);
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(entry.content, flush: true);
    extracted++;
  }
  if (extracted == 0) {
    throw const PypyAssetException('PyPy archive contains no files');
  }
}

/// Extracts a zip archive while rejecting unsafe relative paths.
Future<void> extractPypyZip({
  required List<int> archiveBytes,
  required Directory targetDirectory,
  String? expectedTopDirectory,
}) async {
  final archive = _decodePypyArchive(archiveBytes, 'archive.zip');
  await targetDirectory.create(recursive: true);
  final normalizedTop = expectedTopDirectory?.replaceAll('\\', '/');
  var extracted = 0;
  for (final entry in archive) {
    final normalized = entry.name.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) continue;
    if (segments.any((segment) => segment == '.' || segment == '..')) {
      throw PypyAssetException('Unsafe archive entry: ${entry.name}');
    }
    var relativeSegments = segments;
    if (normalizedTop != null && normalizedTop.isNotEmpty) {
      if (segments.first != normalizedTop) continue;
      relativeSegments = segments.skip(1).toList();
      if (relativeSegments.isEmpty) continue;
    }
    final destinationPath = p.joinAll([
      targetDirectory.path,
      ...relativeSegments,
    ]);
    if (entry.isDirectory) {
      await Directory(destinationPath).create(recursive: true);
      continue;
    }
    if (entry.isSymbolicLink) continue;
    final destination = File(destinationPath);
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(entry.content, flush: true);
    extracted++;
  }
  if (extracted == 0) {
    throw const PypyAssetException('PyPy archive contains no files');
  }
}

/// Extracts the platform subdirectory of a wheelhouse zip and verifies file
/// SHA-256 values recorded in the manifest.
Future<void> extractPypyWheelhouse({
  required List<int> archiveBytes,
  required PypyWheelhousePlatform platform,
  required Directory targetDirectory,
}) async {
  final archive = _decodePypyArchive(archiveBytes, 'wheelhouse.zip');
  await targetDirectory.create(recursive: true);
  final top = platform.dir.replaceAll('\\', '/');
  var extracted = 0;
  for (final entry in archive) {
    final normalized = entry.name.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.length < 2 || segments.first != top) continue;
    if (segments.any((segment) => segment == '.' || segment == '..')) {
      throw PypyAssetException('Unsafe archive entry: ${entry.name}');
    }
    final destinationPath = p.joinAll([
      targetDirectory.path,
      ...segments.skip(1),
    ]);
    if (entry.isDirectory) {
      await Directory(destinationPath).create(recursive: true);
      continue;
    }
    if (entry.isSymbolicLink) continue;
    final destination = File(destinationPath);
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(entry.content, flush: true);
    extracted++;
  }
  if (extracted == 0) {
    throw PypyAssetException('PyPy wheelhouse 缺少平台目录: $top');
  }
  for (final file in platform.files) {
    final extractedFile = File(p.join(targetDirectory.path, file.file));
    if (!await extractedFile.exists()) {
      throw PypyAssetException('PyPy wheelhouse 缺少文件: ${file.file}');
    }
    final bytes = await extractedFile.readAsBytes();
    final digest = sha256.convert(bytes).toString().toLowerCase();
    if (digest != file.sha256.toLowerCase()) {
      throw PypyAssetException('PyPy wheelhouse 文件校验失败: ${file.file}');
    }
  }
}
