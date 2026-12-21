import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../models/local_deployment_progress.dart';
import '../models/network_settings.dart';
import 'local_operation_cancellation.dart';
import 'network_client.dart';

class ReleaseAssetException implements Exception {
  const ReleaseAssetException(this.message, {this.attempts = const []});

  final String message;
  final List<String> attempts;

  @override
  String toString() => 'ReleaseAssetException: $message';
}

class ReleaseAsset {
  const ReleaseAsset({
    required this.tag,
    required this.name,
    required this.sha256Digest,
    required this.size,
    required this.downloadUri,
  });

  final String tag;
  final String name;
  final String sha256Digest;
  final int size;
  final Uri downloadUri;
}

class ReleaseExecutableInfo {
  const ReleaseExecutableInfo({
    required this.tag,
    required this.assetName,
    required this.sha256Digest,
    required this.size,
    required this.routeId,
    required this.executablePath,
  });

  final String tag;
  final String assetName;
  final String sha256Digest;
  final int size;
  final String routeId;
  final String executablePath;
}

typedef ReleaseClientProvider = Future<http.Client> Function(
  NetworkSettings settings,
);

String releasePlatformKey({
  required bool isWindows,
  required bool isMacOS,
  required Abi abi,
}) {
  if (isWindows) {
    if (abi == Abi.windowsX64) return 'windows-x64';
    if (abi == Abi.windowsArm64) return 'windows-arm64';
  } else if (isMacOS) {
    if (abi == Abi.macosX64) return 'macos-x64';
    if (abi == Abi.macosArm64) return 'macos-arm64';
  } else {
    if (abi == Abi.linuxX64) return 'linux-x64';
    if (abi == Abi.linuxArm64) return 'linux-arm64';
  }
  throw ReleaseAssetException(
    'Unsupported platform for release CLI builds: $abi '
    '(windows=$isWindows, macos=$isMacOS)',
  );
}

String releaseExecutableName({required bool isWindows}) =>
    isWindows ? 'OlivOS.exe' : 'OlivOS';

/// Returns candidate release asset names, preferring the canonical name and
/// falling back to the tag-suffixed copy shipped by OlivOS releases.
List<String> releaseAssetCandidates({
  required bool isWindows,
  required bool isMacOS,
  required Abi abi,
  required String tag,
}) {
  final platform = releasePlatformKey(
    isWindows: isWindows,
    isMacOS: isMacOS,
    abi: abi,
  );
  final base = switch (platform) {
    'windows-x64' => 'OlivOS-Win-CLI.zip',
    'windows-arm64' => 'OlivOS-Win-CLI-arm64.zip',
    'linux-x64' => 'OlivOS-Linux.zip',
    'linux-arm64' => 'OlivOS-Linux-arm64.zip',
    'macos-x64' => 'OlivOS-MacOS.zip',
    'macos-arm64' => 'OlivOS-MacOS-arm64.zip',
    _ => throw ReleaseAssetException('Unsupported release platform: $platform'),
  };
  final stem = base.substring(0, base.length - '.zip'.length);
  return <String>[base, '$stem-$tag.zip'];
}

class ReleaseAssetRepository {
  ReleaseAssetRepository({
    http.Client? client,
    ReleaseClientProvider? clientProvider,
    this.owner = 'OlivOS-Team',
    this.repo = 'OlivOS',
    String apiBase = 'https://api.github.com',
    this.requestTimeout = const Duration(seconds: 90),
    bool? isWindows,
    bool? isMacOS,
    Abi? abi,
  }) : _clientOverride = client,
       _clientProvider = clientProvider ?? NetworkClientFactory.create,
       apiBase = apiBase.replaceAll(RegExp(r'/+$'), ''),
       _isWindows = isWindows ?? Platform.isWindows,
       _isMacOS = isMacOS ?? Platform.isMacOS,
       _abi = abi ?? Abi.current();

  final http.Client? _clientOverride;
  final ReleaseClientProvider _clientProvider;
  final String owner;
  final String repo;
  final String apiBase;
  final Duration requestTimeout;
  final bool _isWindows;
  final bool _isMacOS;
  final Abi _abi;

  Map<String, String> get _apiHeaders => const <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'OlivOS-Companion',
  };

  Map<String, String> get _downloadHeaders => const <String, String>{
    'User-Agent': 'OlivOS-Companion',
  };

  Future<T> _withClient<T>(
    NetworkSettings network,
    Future<T> Function(http.Client client) action,
  ) async {
    final override = _clientOverride;
    if (override != null) return action(override);
    final client = await _clientProvider(network);
    try {
      return await action(client);
    } finally {
      client.close();
    }
  }

  Future<ReleaseAsset> resolveAsset({
    required String tag,
    NetworkSettings network = const NetworkSettings(),
    LocalOperationCancellation? cancellation,
  }) {
    cancellation?.throwIfCancelled();
    final trimmedTag = tag.trim();
    if (trimmedTag.isEmpty) {
      throw const ReleaseAssetException('Release tag must not be empty');
    }
    final candidates = releaseAssetCandidates(
      isWindows: _isWindows,
      isMacOS: _isMacOS,
      abi: _abi,
      tag: trimmedTag,
    );
    final target = Uri.parse(
      '$apiBase/repos/$owner/$repo/releases/tags/'
      '${Uri.encodeComponent(trimmedTag)}',
    );
    return _withClient(network, (client) async {
      final routes = network.downloadRoutes(
        target,
        variables: <String, String>{
          'owner': owner,
          'repo': repo,
          'tag': trimmedTag,
        },
      );
      final attempts = <String>[];
      var sawNotFound = false;
      for (final route in routes) {
        cancellation?.throwIfCancelled();
        try {
          final response = await client
              .get(route.uri, headers: _apiHeaders)
              .timeout(requestTimeout);
          cancellation?.throwIfCancelled();
          if (response.statusCode == 200) {
            return _parseRelease(response.bodyBytes, trimmedTag, candidates);
          }
          if (response.statusCode == 404) sawNotFound = true;
          attempts.add('${route.id}: HTTP ${response.statusCode}');
        } on LocalInstanceCancelledException {
          rethrow;
        } on ReleaseAssetException catch (error) {
          attempts.add('${route.id}: ${error.message}');
        } catch (error) {
          attempts.add('${route.id}: $error');
        }
      }
      if (sawNotFound) {
        throw ReleaseAssetException(
          'Release not found for tag $trimmedTag',
          attempts: attempts,
        );
      }
      throw ReleaseAssetException(
        'GitHub release metadata request failed for $trimmedTag',
        attempts: attempts,
      );
    });
  }

  ReleaseAsset _parseRelease(
    List<int> bodyBytes,
    String tag,
    List<String> candidates,
  ) {
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bodyBytes));
    } catch (_) {
      throw const ReleaseAssetException(
        'Release metadata response is not valid JSON',
      );
    }
    if (decoded is! Map) {
      throw const ReleaseAssetException('Unexpected release metadata response');
    }
    final release = Map<String, dynamic>.from(decoded);
    if (release['tag_name'] != tag) {
      throw ReleaseAssetException(
        'Release tag mismatch: expected $tag, got ${release['tag_name']}',
      );
    }
    if (release['draft'] == true) {
      throw ReleaseAssetException('Release $tag is a draft');
    }
    final assetsRaw = release['assets'];
    if (assetsRaw is! List) {
      throw const ReleaseAssetException('Release metadata has no assets');
    }
    final assets = <String, Map<String, dynamic>>{};
    for (final item in assetsRaw) {
      if (item is! Map) continue;
      final name = item['name'];
      if (name is String && name.isNotEmpty) {
        assets[name] = Map<String, dynamic>.from(item);
      }
    }
    for (final candidate in candidates) {
      final asset = assets[candidate];
      if (asset == null) continue;
      final size = asset['size'];
      final digest = asset['digest'];
      final rawUrl = asset['browser_download_url'];
      if (size is! int || size <= 0) {
        throw ReleaseAssetException(
          'Release asset $candidate has an invalid size',
        );
      }
      if (digest is! String ||
          !RegExp(r'^sha256:[0-9a-fA-F]{64}$').hasMatch(digest)) {
        throw ReleaseAssetException(
          'Release asset $candidate is missing a SHA-256 digest',
        );
      }
      final url = rawUrl is String ? Uri.tryParse(rawUrl) : null;
      if (url == null || url.scheme != 'https' || url.host.isEmpty) {
        throw ReleaseAssetException(
          'Release asset $candidate has an invalid download URL',
        );
      }
      return ReleaseAsset(
        tag: tag,
        name: candidate,
        sha256Digest: digest.substring('sha256:'.length).toLowerCase(),
        size: size,
        downloadUri: url,
      );
    }
    throw ReleaseAssetException(
      'Release $tag does not contain a CLI build for '
      '${releasePlatformKey(isWindows: _isWindows, isMacOS: _isMacOS, abi: _abi)}',
    );
  }

  Future<ReleaseExecutableInfo> ensureExecutable({
    required String tag,
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    bool force = false,
    Future<void> Function()? beforeInstall,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final trimmedTag = tag.trim();
    if (trimmedTag.isEmpty) {
      throw const ReleaseAssetException('Release tag must not be empty');
    }
    final platformKey = releasePlatformKey(
      isWindows: _isWindows,
      isMacOS: _isMacOS,
      abi: _abi,
    );
    final executableName = releaseExecutableName(isWindows: _isWindows);
    final executableFilePath = paths.releaseExecutablePath(
      isWindows: _isWindows,
    );
    if (!force) {
      final existing = await _readInstanceMetadata(
        paths.releaseMetadataPath,
        executableFilePath,
        trimmedTag,
        platformKey,
      );
      if (existing != null) {
        final detail =
            '${existing.assetName} · '
            'sha256 ${existing.sha256Digest.substring(0, 12)}';
        progress?.start(
          LocalDeploymentStep.downloadRelease,
          progress: 1,
          detail: '${existing.assetName} · ${existing.tag}',
        );
        progress?.complete(LocalDeploymentStep.downloadRelease, detail: detail);
        return existing;
      }
    }
    progress?.start(
      LocalDeploymentStep.downloadRelease,
      progress: 0,
      detail: trimmedTag,
    );
    try {
      final asset = await resolveAsset(
        tag: trimmedTag,
        network: network,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      progress?.update(
        LocalDeploymentStep.downloadRelease,
        progress: 0.05,
        detail: '$trimmedTag · ${asset.name}',
      );
      final cached = await _ensureCachedArchive(
        asset: asset,
        directories: directories,
        network: network,
        platformKey: platformKey,
        progress: progress,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      progress?.update(
        LocalDeploymentStep.downloadRelease,
        progress: 0.9,
        detail: '$trimmedTag · ${asset.name}',
      );
      cancellation?.throwIfCancelled();
      if (beforeInstall != null) {
        await beforeInstall();
      }
      cancellation?.throwIfCancelled();
      await _extractExecutable(
        archiveFile: cached.archive,
        executableName: executableName,
        executablePath: executableFilePath,
        metadataPath: paths.releaseMetadataPath,
        platformKey: platformKey,
        asset: asset,
        routeId: cached.routeId,
        cancellation: cancellation,
      );
      progress?.complete(
        LocalDeploymentStep.downloadRelease,
        detail: '${asset.name} · sha256 ${asset.sha256Digest.substring(0, 12)}',
      );
      return ReleaseExecutableInfo(
        tag: asset.tag,
        assetName: asset.name,
        sha256Digest: asset.sha256Digest,
        size: asset.size,
        routeId: cached.routeId,
        executablePath: executableFilePath,
      );
    } on LocalInstanceCancelledException {
      rethrow;
    } on ReleaseAssetException {
      progress?.fail(
        LocalDeploymentStep.downloadRelease,
        detail: 'Failed to download release build',
      );
      rethrow;
    } catch (error) {
      progress?.fail(LocalDeploymentStep.downloadRelease, detail: '$error');
      throw ReleaseAssetException('Failed to prepare release build: $error');
    }
  }

  Future<ReleaseExecutableInfo?> _readInstanceMetadata(
    String metadataPath,
    String executablePath,
    String tag,
    String platformKey,
  ) async {
    try {
      final file = File(metadataPath);
      if (!await file.exists()) return null;
      if (!await File(executablePath).exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final metadata = Map<String, dynamic>.from(decoded);
      if (metadata['tag'] != tag ||
          metadata['platform'] != platformKey ||
          metadata['executableName'] != p.basename(executablePath)) {
        return null;
      }
      final assetName = metadata['assetName'];
      final sha = metadata['sha256'];
      final size = metadata['size'];
      final routeId = metadata['routeId'];
      final exe = metadata['executableName'];
      if (assetName is! String ||
          sha is! String ||
          sha.length != 64 ||
          size is! int ||
          routeId is! String ||
          exe is! String) {
        return null;
      }
      return ReleaseExecutableInfo(
        tag: tag,
        assetName: assetName,
        sha256Digest: sha,
        size: size,
        routeId: routeId,
        executablePath: executablePath,
      );
    } catch (_) {
      return null;
    }
  }

  Future<({File archive, String routeId})> _ensureCachedArchive({
    required ReleaseAsset asset,
    required LocalDirectories directories,
    required NetworkSettings network,
    required String platformKey,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final cacheDir = Directory(
      p.join(
        directories.cache.path,
        'releases',
        _safePathSegment(asset.tag),
        platformKey,
      ),
    );
    await cacheDir.create(recursive: true);
    final archive = File(p.join(cacheDir.path, asset.name));
    final metadataFile = File(p.join(cacheDir.path, '.metadata.json'));
    if (await _cachedArchiveValid(archive, metadataFile, asset)) {
      String routeId = 'cache';
      try {
        final metadata = jsonDecode(await metadataFile.readAsString());
        if (metadata is Map && metadata['routeId'] is String) {
          routeId = metadata['routeId'] as String;
        }
      } catch (_) {
        // Fall back to the cache label.
      }
      return (archive: archive, routeId: routeId);
    }

    final routes = network.downloadRoutes(
      asset.downloadUri,
      variables: <String, String>{
        'owner': owner,
        'repo': repo,
        'tag': asset.tag,
        'asset': asset.name,
      },
    );
    final attempts = <String>[];
    final result = await _withClient(network, (client) async {
      for (final route in routes) {
        cancellation?.throwIfCancelled();
        final temp = File(
          p.join(
            cacheDir.path,
            '.download-$pid-${DateTime.now().microsecondsSinceEpoch}.tmp',
          ),
        );
        IOSink? sink;
        try {
          progress?.update(
            LocalDeploymentStep.downloadRelease,
            progress: 0.08,
            detail: '${asset.tag} · ${route.name}',
          );
          final request = http.Request('GET', route.uri)
            ..headers.addAll(_downloadHeaders);
          final response = await client.send(request).timeout(requestTimeout);
          cancellation?.throwIfCancelled();
          if (response.statusCode != 200) {
            await response.stream.drain<void>();
            throw ReleaseAssetException('HTTP ${response.statusCode}');
          }
          sink = temp.openWrite();
          final digestSink = _DigestSink();
          final hashInput = sha256.startChunkedConversion(digestSink);
          var received = 0;
          var lastFraction = -1.0;
          final stopwatch = Stopwatch()..start();
          double? speed() {
            final elapsed = stopwatch.elapsedMicroseconds;
            if (elapsed <= 0) return null;
            return received * 1000000 / elapsed;
          }

          await for (final chunk in response.stream.timeout(requestTimeout)) {
            cancellation?.throwIfCancelled();
            sink.add(chunk);
            hashInput.add(chunk);
            received += chunk.length;
            final fraction = (received / asset.size).clamp(0.0, 1.0);
            if (fraction - lastFraction >= 0.01 || received >= asset.size) {
              lastFraction = fraction;
              progress?.update(
                LocalDeploymentStep.downloadRelease,
                progress: 0.08 + 0.78 * fraction,
                detail:
                    '${asset.tag} · ${route.name} · '
                    '${formatProgressTransfer(received, asset.size, bytesPerSecond: speed())}',
              );
            }
          }
          cancellation?.throwIfCancelled();
          await sink.flush();
          await sink.close();
          sink = null;
          hashInput.close();
          stopwatch.stop();
          final actual = digestSink.value?.toString().toLowerCase();
          if (received != asset.size) {
            throw ReleaseAssetException(
              'Size mismatch: expected ${asset.size}, got $received',
            );
          }
          if (actual != asset.sha256Digest) {
            throw ReleaseAssetException('SHA-256 digest mismatch');
          }
          cancellation?.throwIfCancelled();
          if (await archive.exists()) await archive.delete();
          await temp.rename(archive.path);
          final metadataTemp = File(
            '${metadataFile.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
          );
          try {
            await metadataTemp.writeAsString(
              jsonEncode(<String, Object?>{
                'tag': asset.tag,
                'assetName': asset.name,
                'sha256': asset.sha256Digest,
                'size': asset.size,
                'platform': platformKey,
                'routeId': route.id,
                'verifiedAt': DateTime.now().toUtc().toIso8601String(),
              }),
              flush: true,
            );
            try {
              await metadataTemp.rename(metadataFile.path);
            } catch (_) {
              if (await metadataFile.exists()) {
                await metadataFile.delete();
              }
              await metadataTemp.rename(metadataFile.path);
            }
          } finally {
            if (await metadataTemp.exists()) {
              try {
                await metadataTemp.delete();
              } catch (_) {
                // Best-effort cleanup.
              }
            }
          }
          return (archive: archive, routeId: route.id);
        } on LocalInstanceCancelledException {
          try {
            await sink?.close();
          } catch (_) {
            // Ignore sink cleanup errors.
          }
          if (await temp.exists()) {
            try {
              await temp.delete();
            } catch (_) {
              // Best-effort cleanup.
            }
          }
          rethrow;
        } catch (error) {
          attempts.add('${route.id}: $error');
          try {
            await sink?.close();
          } catch (_) {
            // Ignore sink cleanup errors.
          }
          if (await temp.exists()) {
            try {
              await temp.delete();
            } catch (_) {
              // Best-effort cleanup.
            }
          }
        }
      }
      throw ReleaseAssetException(
        'All download routes failed for ${asset.name}',
        attempts: attempts,
      );
    });
    return result;
  }

  Future<bool> _cachedArchiveValid(
    File archive,
    File metadataFile,
    ReleaseAsset asset,
  ) async {
    try {
      if (!await archive.exists() || !await metadataFile.exists()) return false;
      if (await archive.length() != asset.size) return false;
      final decoded = jsonDecode(await metadataFile.readAsString());
      if (decoded is! Map) return false;
      if (decoded['sha256'] != asset.sha256Digest ||
          decoded['size'] != asset.size ||
          decoded['assetName'] != asset.name) {
        return false;
      }
      final digest = await _sha256File(archive);
      if (digest != asset.sha256Digest) return false;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _extractExecutable({
    required File archiveFile,
    required String executableName,
    required String executablePath,
    required String metadataPath,
    required String platformKey,
    required ReleaseAsset asset,
    required String routeId,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final archiveBytes = await archiveFile.readAsBytes();
    cancellation?.throwIfCancelled();
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(archiveBytes, verify: true);
    } catch (error) {
      throw ReleaseAssetException('Invalid release zip archive: $error');
    }
    final entries = <ArchiveFile>[];
    for (final entry in archive) {
      if (entry.isDirectory) continue;
      entries.add(entry);
    }
    if (entries.length != 1) {
      throw ReleaseAssetException(
        'Release archive must contain exactly one executable',
      );
    }
    final entry = entries.single;
    if (!entry.isFile || entry.isSymbolicLink) {
      throw const ReleaseAssetException(
        'Release archive contains an unsupported entry',
      );
    }
    final normalized = entry.name.replaceAll('\\', '/');
    if (normalized != executableName ||
        normalized.contains('/') ||
        normalized.contains('..')) {
      throw ReleaseAssetException(
        'Unexpected executable in release archive: ${entry.name}',
      );
    }
    final executable = File(executablePath);
    final runtimeDir = executable.parent;
    await runtimeDir.create(recursive: true);
    final temporary = File(
      p.join(
        runtimeDir.path,
        '.${p.basename(executablePath)}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      cancellation?.throwIfCancelled();
      await temporary.writeAsBytes(entry.content, flush: true);
      cancellation?.throwIfCancelled();
      if (!_isWindows) {
        final chmod = await Process.run('chmod', ['755', temporary.path]);
        if (chmod.exitCode != 0) {
          throw ReleaseAssetException(
            'Failed to mark release executable as executable',
          );
        }
      }
      cancellation?.throwIfCancelled();
      try {
        await temporary.rename(executable.path);
      } catch (_) {
        if (await executable.exists()) {
          await executable.delete();
        }
        await temporary.rename(executable.path);
      }
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
    final metadataFile = File(metadataPath);
    final temporaryMetadata = File(
      '${metadataFile.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await temporaryMetadata.writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'tag': asset.tag,
          'assetName': asset.name,
          'sha256': asset.sha256Digest,
          'size': asset.size,
          'platform': platformKey,
          'routeId': routeId,
          'executableName': executableName,
          'installedAt': DateTime.now().toUtc().toIso8601String(),
        }),
        flush: true,
      );
      try {
        await temporaryMetadata.rename(metadataFile.path);
      } catch (_) {
        if (await metadataFile.exists()) {
          await metadataFile.delete();
        }
        await temporaryMetadata.rename(metadataFile.path);
      }
    } finally {
      if (await temporaryMetadata.exists()) {
        try {
          await temporaryMetadata.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
  }

  String _safePathSegment(String value) {
    final cleaned = value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return cleaned.isEmpty ? '_' : cleaned;
  }
}

Future<String> _sha256File(File file) async {
  final sink = _DigestSink();
  final input = sha256.startChunkedConversion(sink);
  await for (final chunk in file.openRead()) {
    input.add(chunk);
  }
  input.close();
  return sink.value.toString().toLowerCase();
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
