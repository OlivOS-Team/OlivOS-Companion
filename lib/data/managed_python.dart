import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

class ManagedPythonException implements Exception {
  const ManagedPythonException(this.message);

  final String message;

  @override
  String toString() => 'ManagedPythonException: $message';
}

/// A concrete python-build-standalone build selected from a GitHub release.
class ManagedPythonAsset {
  const ManagedPythonAsset({
    required this.version,
    required this.patch,
    required this.name,
    required this.url,
    this.sha256Digest,
  });

  /// Full version such as `3.11.18`.
  final String version;
  final int patch;
  final String name;
  final Uri url;
  final String? sha256Digest;

  /// Directory name under the managed Python root. Deliberately not named
  /// like uv's managed Python directories so uv never treats it as its own
  /// installation or creates minor-version links.
  String get directoryName => 'python-$version';
}

/// Maps the current platform to a python-build-standalone target triple.
String pythonPlatformTriple({
  required bool isWindows,
  required bool isMacOS,
  required Abi abi,
}) {
  if (isWindows) {
    if (abi == Abi.windowsX64) return 'x86_64-pc-windows-msvc';
    if (abi == Abi.windowsArm64) return 'aarch64-pc-windows-msvc';
  } else if (isMacOS) {
    if (abi == Abi.macosX64) return 'x86_64-apple-darwin';
    if (abi == Abi.macosArm64) return 'aarch64-apple-darwin';
  } else {
    if (abi == Abi.linuxX64) return 'x86_64-unknown-linux-gnu';
    if (abi == Abi.linuxArm64) return 'aarch64-unknown-linux-gnu';
  }
  throw ManagedPythonException(
    'Unsupported platform for managed Python: $abi '
    '(windows=$isWindows, macos=$isMacOS)',
  );
}

/// Selects the highest matching CPython build for [version].
///
/// [version] is normally a major.minor request such as `3.11`; an exact
/// version such as `3.11.18` is also accepted.
ManagedPythonAsset? selectManagedPythonAsset({
  required Map<String, dynamic> release,
  required String version,
  required bool isWindows,
  required bool isMacOS,
  required Abi abi,
}) {
  final trimmed = version.trim();
  final parts = trimmed.split('.');
  if (parts.length < 2 || parts.length > 3) {
    throw ManagedPythonException('Invalid managed Python version: $version');
  }
  final major = int.tryParse(parts[0]);
  final minor = int.tryParse(parts[1]);
  if (major == null || minor == null) {
    throw ManagedPythonException('Invalid managed Python version: $version');
  }
  final requestedPatch = parts.length == 3 ? int.tryParse(parts[2]) : null;
  if (parts.length == 3 && requestedPatch == null) {
    throw ManagedPythonException('Invalid managed Python version: $version');
  }
  final triple = pythonPlatformTriple(
    isWindows: isWindows,
    isMacOS: isMacOS,
    abi: abi,
  );
  final versionPart = requestedPatch == null
      ? 'cpython-$major\\.$minor\\.(\\d+)\\+[^-]+-'
      : 'cpython-$major\\.$minor\\.$requestedPatch\\+[^-]+-';
  final pattern = RegExp(
    '^$versionPart${RegExp.escape(triple)}-install_only_stripped\\.tar\\.gz\$',
  );
  final assets = release['assets'];
  if (assets is! List) return null;
  final tagName = release['tag_name'];
  ManagedPythonAsset? best;
  for (final item in assets) {
    if (item is! Map) continue;
    final name = item['name'];
    if (name is! String) continue;
    final match = pattern.firstMatch(name);
    if (match == null) continue;
    final patch = requestedPatch ?? int.tryParse(match.group(1) ?? '');
    if (patch == null) continue;
    if (best != null && patch <= best.patch) continue;
    Uri? url;
    final rawUrl = item['browser_download_url'];
    if (rawUrl is String && rawUrl.isNotEmpty) {
      url = Uri.tryParse(rawUrl);
    }
    if (url == null) {
      if (tagName is! String || tagName.isEmpty) continue;
      url = Uri.parse(
        'https://github.com/astral-sh/python-build-standalone/releases/'
        'download/$tagName/${Uri.encodeComponent(name)}',
      );
    }
    final digest = item['digest'];
    String? sha256Digest;
    if (digest is String && digest.toLowerCase().startsWith('sha256:')) {
      sha256Digest = digest.substring('sha256:'.length).toLowerCase();
    }
    best = ManagedPythonAsset(
      version: '$major.$minor.$patch',
      patch: patch,
      name: name,
      url: url,
      sha256Digest: sha256Digest,
    );
  }
  return best;
}

/// Extracts a python-build-standalone `.tar.gz` archive into [targetDirectory].
///
/// The archive's single leading directory (`python/`) is stripped.
Future<void> extractManagedPythonArchive({
  required List<int> archiveBytes,
  required Directory targetDirectory,
  required bool isWindows,
}) async {
  final List<int> tarBytes;
  try {
    tarBytes = const GZipDecoder().decodeBytes(archiveBytes);
  } catch (error) {
    throw ManagedPythonException('Invalid Python archive: $error');
  }
  final Archive archive;
  try {
    archive = TarDecoder().decodeBytes(tarBytes, verify: true);
  } catch (error) {
    throw ManagedPythonException('Invalid Python tar archive: $error');
  }
  await targetDirectory.create(recursive: true);
  var extracted = 0;
  for (final entry in archive) {
    final normalized = entry.name.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.length < 2) continue;
    if (segments.any((segment) => segment == '.' || segment == '..')) {
      throw ManagedPythonException('Unsafe archive entry: ${entry.name}');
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
    throw const ManagedPythonException('Python archive contains no files');
  }
}
