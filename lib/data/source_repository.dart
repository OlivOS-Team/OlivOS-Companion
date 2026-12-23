import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/local_paths.dart';
import '../core/source_version.dart';
import '../models/local_deployment_progress.dart';
import '../models/network_settings.dart';
import 'local_operation_cancellation.dart';
import 'network_client.dart';

enum SourceFailure {
  network,
  invalidTag,
  invalidResponse,
  verificationFailed,
  extractionFailed,
}

class SourceException implements Exception {
  const SourceException(
    this.failure,
    this.message, {
    this.attempts = const <String>[],
  });

  final SourceFailure failure;
  final String message;
  final List<String> attempts;

  @override
  String toString() => 'SourceException(${failure.name}: $message)';
}

class SourceTagInfo {
  const SourceTagInfo({required this.name, this.commitSha});

  final String name;
  final String? commitSha;

  /// Pre-release tags contain a suffix such as `-beta.10`.
  bool get isPrerelease => name.contains('-');
}

/// Resolved branch or commit head used for rolling snapshots.
class SourceBranchHead {
  const SourceBranchHead({
    required this.branch,
    required this.commitSha,
    required this.treeSha,
  });

  final String branch;
  final String commitSha;
  final String treeSha;

  String get shortSha => shortCommitSha(commitSha);
}

/// Available OlivOS versions: published tags plus the rolling main branch.
class SourceVersionCatalog {
  const SourceVersionCatalog({
    required this.tags,
    this.rolling,
    this.rollingError,
  });

  final List<SourceTagInfo> tags;
  final SourceBranchHead? rolling;
  final String? rollingError;

  bool get isEmpty => tags.isEmpty && rolling == null;
}

class SourceSnapshot {
  const SourceSnapshot({
    required this.tag,
    required this.commitSha,
    required this.treeSha,
    required this.directory,
    required this.routeId,
    required this.verifiedAt,
    required this.fileCount,
    required this.archiveSha256,
  });

  final String tag;
  final String commitSha;
  final String treeSha;
  final String directory;
  final String routeId;
  final DateTime verifiedAt;
  final int fileCount;
  final String archiveSha256;
}

/// Fetches OlivOS source snapshots from GitHub tag archives.
///
/// Only tags are supported. Each archive is verified against the commit tree
/// returned by the GitHub API before it is promoted to the cache.
typedef SourceClientProvider = Future<http.Client> Function(
  NetworkSettings settings,
);

class SourceRepository {
  SourceRepository({
    http.Client? client,
    SourceClientProvider? clientProvider,
    this.owner = 'OlivOS-Team',
    this.repo = 'OlivOS',
    String apiBase = 'https://api.github.com',
    this.requestTimeout = const Duration(seconds: 90),
  }) : _clientOverride = client,
       _clientProvider = clientProvider ?? NetworkClientFactory.create,
       apiBase = apiBase.replaceAll(RegExp(r'/+$'), '');

  static const _schemaVersion = 1;

  final http.Client? _clientOverride;
  final SourceClientProvider _clientProvider;
  final String owner;
  final String repo;
  final String apiBase;
  final Duration requestTimeout;

  Map<String, String> get _apiHeaders => const <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'OlivOS-Companion',
  };

  Map<String, String> get _downloadHeaders => const <String, String>{
    'User-Agent': 'OlivOS-Companion',
  };

  Uri _api(String pathAndQuery) => Uri.parse('$apiBase$pathAndQuery');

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

  Future<List<SourceTagInfo>> listTags({
    NetworkSettings network = const NetworkSettings(),
  }) {
    return _withClient(network, (client) async {
      final tags = <SourceTagInfo>[];
      Uri? next = _api('/repos/$owner/$repo/tags?per_page=100');
      var pages = 0;
      while (next != null && pages < 10) {
        pages++;
        final page = await _apiRequest<({List<SourceTagInfo> tags, Uri? next})>(
          client,
          next,
          network,
          (response) {
            final decoded = _decodeJson(response);
            if (decoded is! List) {
              throw const SourceException(
                SourceFailure.invalidResponse,
                'Unexpected tags response',
              );
            }
            final pageTags = <SourceTagInfo>[];
            for (final item in decoded) {
              if (item is! Map) continue;
              final name = item['name'];
              if (name is! String || name.trim().isEmpty) continue;
              final commit = item['commit'];
              final sha = commit is Map && commit['sha'] is String
                  ? commit['sha'] as String
                  : null;
              pageTags.add(SourceTagInfo(name: name, commitSha: sha));
            }
            return (tags: pageTags, next: _nextLink(response.headers['link']));
          },
        );
        tags.addAll(page.tags);
        next = page.next;
      }
      return tags;
    });
  }

  SourceSnapshot? readCachedSnapshot({
    required String tag,
    required LocalDirectories directories,
    String? commitSha,
  }) {
    try {
      final trimmedTag = tag.trim();
      if (trimmedTag.isEmpty) return null;
      final String key;
      if (isRollingVersionTag(trimmedTag)) {
        final pinned = commitSha?.trim() ?? '';
        if (pinned.isEmpty) return null;
        key = rollingSnapshotKey(pinned);
      } else {
        key = trimmedTag;
      }
      final metadata = _metadataFileForKey(directories, key);
      if (!metadata.existsSync()) return null;
      final decoded = jsonDecode(metadata.readAsStringSync());
      if (decoded is! Map) return null;
      final snapshot = _snapshotFromJson(Map<String, dynamic>.from(decoded));
      if (snapshot.tag != trimmedTag) return null;
      if (isRollingVersionTag(trimmedTag) &&
          snapshot.commitSha != commitSha!.trim()) {
        return null;
      }
      if (!Directory(snapshot.directory).existsSync()) return null;
      return snapshot;
    } catch (_) {
      return null;
    }
  }

  Future<SourceVersionCatalog> listVersions({
    NetworkSettings network = const NetworkSettings(),
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final tagsFuture = listTags(network: network);
    String? rollingError;
    final rollingFuture = () async {
      try {
        return await getBranchHead(
          branch: rollingBranchName,
          network: network,
          cancellation: cancellation,
        );
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (error) {
        rollingError = '$error';
        return null;
      }
    }();
    final results = await Future.wait<Object?>([
      tagsFuture,
      rollingFuture,
    ], eagerError: true);
    cancellation?.throwIfCancelled();
    final tags = results[0]! as List<SourceTagInfo>;
    final rolling = results[1] as SourceBranchHead?;
    final visibleTags = tags
        .where((tag) => tag.name.trim() != rollingVersionId)
        .toList(growable: false);
    return SourceVersionCatalog(
      tags: visibleTags,
      rolling: rolling,
      rollingError: rollingError,
    );
  }

  Future<SourceBranchHead> getBranchHead({
    String branch = rollingBranchName,
    NetworkSettings network = const NetworkSettings(),
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final trimmedBranch = branch.trim();
    if (trimmedBranch.isEmpty) {
      throw const SourceException(
        SourceFailure.invalidTag,
        'Source branch must not be empty',
      );
    }
    return _withClient(network, (client) async {
      return _resolveCommitHead(
        client,
        trimmedBranch,
        network,
        branch: true,
        cancellation: cancellation,
      );
    });
  }

  Future<SourceSnapshot> ensureSnapshot({
    required String tag,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
    SourceBranchHead? resolvedRollingHead,
    String? rollingCommitSha,
  }) async {
    cancellation?.throwIfCancelled();
    final trimmedTag = tag.trim();
    if (trimmedTag.isEmpty) {
      throw const SourceException(
        SourceFailure.invalidTag,
        'Source tag must not be empty',
      );
    }
    if (isRollingVersionTag(trimmedTag)) {
      return _ensureRollingSnapshot(
        directories: directories,
        network: network,
        progress: progress,
        cancellation: cancellation,
        resolvedHead: resolvedRollingHead,
        pinnedCommitSha: rollingCommitSha,
      );
    }
    final cached = readCachedSnapshot(
      tag: trimmedTag,
      directories: directories,
    );
    if (cached != null) return cached;

    return _withClient(network, (client) async {
      progress?.update(
        LocalDeploymentStep.downloadSource,
        progress: 0.01,
        detail: trimmedTag,
      );
      final resolved = await _resolveTag(
        client,
        trimmedTag,
        network,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      progress?.update(
        LocalDeploymentStep.downloadSource,
        progress: 0.05,
        detail: trimmedTag,
      );
      final expectedFiles = await _loadTree(
        client,
        resolved.treeSha,
        network,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      progress?.update(
        LocalDeploymentStep.downloadSource,
        progress: 0.1,
        detail: trimmedTag,
      );

      final archiveTarget = Uri.parse(
        'https://github.com/$owner/$repo/archive/refs/tags/'
        '${Uri.encodeComponent(trimmedTag)}.zip',
      );
      final routes = network.downloadRoutes(
        archiveTarget,
        variables: <String, String>{
          'owner': owner,
          'repo': repo,
          'tag': trimmedTag,
        },
      );

      final attempts = <String>[];
      for (final route in routes) {
        cancellation?.throwIfCancelled();
        progress?.update(
          LocalDeploymentStep.downloadSource,
          progress: 0.12,
          detail: '$trimmedTag · ${route.name}',
        );
        Directory? tempDirectory;
        try {
          final archiveBytes = await _downloadArchiveBytes(
            client: client,
            uri: route.uri,
            headers: _downloadHeaders,
            timeout: requestTimeout,
            cancellation: cancellation,
            onProgress: (fraction, received, total, bytesPerSecond) {
              progress?.update(
                LocalDeploymentStep.downloadSource,
                progress: fraction == null ? null : 0.12 + 0.72 * fraction,
                detail:
                    '$trimmedTag · ${route.name} · '
                    '${formatProgressTransfer(received, total, bytesPerSecond: bytesPerSecond)}',
              );
            },
          );
          progress?.update(
            LocalDeploymentStep.downloadSource,
            progress: 0.86,
            detail: trimmedTag,
          );
          await directories.sources.create(recursive: true);
          tempDirectory = await Directory(
            p.join(
              directories.sources.path,
              '.tmp-$trimmedTag-${DateTime.now().microsecondsSinceEpoch}',
            ),
          ).create(recursive: true);

          cancellation?.throwIfCancelled();
          final fileCount = await _extractAndVerify(
            archiveBytes: archiveBytes,
            targetDirectory: tempDirectory,
            expectedFiles: expectedFiles,
            cancellation: cancellation,
          );
          cancellation?.throwIfCancelled();
          progress?.update(
            LocalDeploymentStep.downloadSource,
            progress: 0.98,
            detail: trimmedTag,
          );

          final finalDirectory = Directory(
            p.join(directories.sources.path, trimmedTag),
          );
          await _promoteDirectory(
            tempDirectory,
            finalDirectory,
            cancellation: cancellation,
          );
          tempDirectory = null;

          final snapshot = SourceSnapshot(
            tag: trimmedTag,
            commitSha: resolved.commitSha,
            treeSha: resolved.treeSha,
            directory: finalDirectory.path,
            routeId: route.id,
            verifiedAt: DateTime.now().toUtc(),
            fileCount: fileCount,
            archiveSha256: sha256.convert(archiveBytes).toString(),
          );
          cancellation?.throwIfCancelled();
          await _writeMetadata(directories, snapshot);
          return snapshot;
        } on LocalInstanceCancelledException {
          if (tempDirectory != null) {
            try {
              await tempDirectory.delete(recursive: true);
            } catch (_) {
              // Best-effort cleanup.
            }
          }
          rethrow;
        } catch (error) {
          attempts.add('${route.id}: $error');
          if (tempDirectory != null) {
            try {
              await tempDirectory.delete(recursive: true);
            } catch (_) {
              // Best-effort cleanup.
            }
          }
        }
      }

      throw SourceException(
        SourceFailure.network,
        'All download routes failed for tag $trimmedTag',
        attempts: attempts,
      );
    });
  }

  Future<SourceSnapshot> _ensureRollingSnapshot({
    required LocalDirectories directories,
    required NetworkSettings network,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
    SourceBranchHead? resolvedHead,
    String? pinnedCommitSha,
  }) async {
    cancellation?.throwIfCancelled();
    return _withClient(network, (client) async {
      progress?.update(
        LocalDeploymentStep.downloadSource,
        progress: 0.01,
        detail: rollingVersionId,
      );
      final pinned = pinnedCommitSha?.trim() ?? '';
      final SourceBranchHead head;
      if (pinned.isNotEmpty) {
        head = await _resolveCommitHead(
          client,
          pinned,
          network,
          branch: false,
          cancellation: cancellation,
        );
      } else if (resolvedHead != null) {
        head = resolvedHead;
      } else {
        head = await _resolveCommitHead(
          client,
          rollingBranchName,
          network,
          branch: true,
          cancellation: cancellation,
        );
      }
      cancellation?.throwIfCancelled();
      final detail = _rollingDetail(head);
      final cached = readCachedSnapshot(
        tag: rollingVersionId,
        directories: directories,
        commitSha: head.commitSha,
      );
      if (cached != null) {
        progress?.update(
          LocalDeploymentStep.downloadSource,
          progress: 0.98,
          detail: detail,
        );
        return cached;
      }
      progress?.update(
        LocalDeploymentStep.downloadSource,
        progress: 0.05,
        detail: detail,
      );
      final expectedFiles = await _loadTree(
        client,
        head.treeSha,
        network,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      progress?.update(
        LocalDeploymentStep.downloadSource,
        progress: 0.1,
        detail: detail,
      );

      final archiveTarget = Uri.parse(
        'https://github.com/$owner/$repo/archive/'
        '${Uri.encodeComponent(head.commitSha)}.zip',
      );
      final routes = network.downloadRoutes(
        archiveTarget,
        variables: <String, String>{
          'owner': owner,
          'repo': repo,
          'tag': rollingVersionId,
          'branch': rollingBranchName,
          'ref': head.commitSha,
        },
      );

      final attempts = <String>[];
      final snapshotKey = rollingSnapshotKey(head.commitSha);
      for (final route in routes) {
        cancellation?.throwIfCancelled();
        progress?.update(
          LocalDeploymentStep.downloadSource,
          progress: 0.12,
          detail: '$detail · ${route.name}',
        );
        Directory? tempDirectory;
        try {
          final archiveBytes = await _downloadArchiveBytes(
            client: client,
            uri: route.uri,
            headers: _downloadHeaders,
            timeout: requestTimeout,
            cancellation: cancellation,
            onProgress: (fraction, received, total, bytesPerSecond) {
              progress?.update(
                LocalDeploymentStep.downloadSource,
                progress: fraction == null ? null : 0.12 + 0.72 * fraction,
                detail:
                    '$detail · ${route.name} · '
                    '${formatProgressTransfer(received, total, bytesPerSecond: bytesPerSecond)}',
              );
            },
          );
          progress?.update(
            LocalDeploymentStep.downloadSource,
            progress: 0.86,
            detail: detail,
          );
          await directories.sources.create(recursive: true);
          tempDirectory = await Directory(
            p.join(
              directories.sources.path,
              '.tmp-main-${shortCommitSha(head.commitSha)}-'
              '${DateTime.now().microsecondsSinceEpoch}',
            ),
          ).create(recursive: true);

          cancellation?.throwIfCancelled();
          final fileCount = await _extractAndVerify(
            archiveBytes: archiveBytes,
            targetDirectory: tempDirectory,
            expectedFiles: expectedFiles,
            cancellation: cancellation,
          );
          cancellation?.throwIfCancelled();
          progress?.update(
            LocalDeploymentStep.downloadSource,
            progress: 0.98,
            detail: detail,
          );

          final finalDirectory = Directory(
            p.join(directories.sources.path, snapshotKey),
          );
          await _promoteDirectory(
            tempDirectory,
            finalDirectory,
            cancellation: cancellation,
          );
          tempDirectory = null;

          final snapshot = SourceSnapshot(
            tag: rollingVersionId,
            commitSha: head.commitSha,
            treeSha: head.treeSha,
            directory: finalDirectory.path,
            routeId: route.id,
            verifiedAt: DateTime.now().toUtc(),
            fileCount: fileCount,
            archiveSha256: sha256.convert(archiveBytes).toString(),
          );
          cancellation?.throwIfCancelled();
          await _writeMetadata(directories, snapshot);
          return snapshot;
        } on LocalInstanceCancelledException {
          if (tempDirectory != null) {
            try {
              await tempDirectory.delete(recursive: true);
            } catch (_) {
              // Best-effort cleanup.
            }
          }
          rethrow;
        } catch (error) {
          attempts.add('${route.id}: $error');
          if (tempDirectory != null) {
            try {
              await tempDirectory.delete(recursive: true);
            } catch (_) {
              // Best-effort cleanup.
            }
          }
        }
      }

      throw SourceException(
        SourceFailure.network,
        'All download routes failed for main (${head.shortSha})',
        attempts: attempts,
      );
    });
  }

  String _rollingDetail(SourceBranchHead head) {
    return 'main（${head.shortSha}）';
  }

  Future<SourceBranchHead> _resolveCommitHead(
    http.Client client,
    String ref,
    NetworkSettings network, {
    required bool branch,
    LocalOperationCancellation? cancellation,
  }) async {
    final target = _api(
      '/repos/$owner/$repo/commits/${Uri.encodeComponent(ref)}',
    );
    return _apiRequest<SourceBranchHead>(
      client,
      target,
      network,
      (response) {
        final decoded = _decodeJson(response);
        if (decoded is! Map) {
          throw const SourceException(
            SourceFailure.invalidResponse,
            'Unexpected commit response',
          );
        }
        final sha = decoded['sha'];
        final commit = decoded['commit'];
        final tree = commit is Map ? commit['tree'] : null;
        final treeSha = tree is Map ? tree['sha'] : null;
        if (sha is! String ||
            sha.trim().isEmpty ||
            treeSha is! String ||
            treeSha.trim().isEmpty) {
          throw const SourceException(
            SourceFailure.invalidResponse,
            'Commit has no tree sha',
          );
        }
        if (!branch && sha.toLowerCase() != ref.toLowerCase()) {
          throw const SourceException(
            SourceFailure.invalidResponse,
            'Commit sha mismatch',
          );
        }
        return SourceBranchHead(
          branch: branch ? ref : rollingBranchName,
          commitSha: sha,
          treeSha: treeSha,
        );
      },
      notFoundFailure: SourceFailure.invalidTag,
      cancellation: cancellation,
    );
  }

  Future<int> pruneRollingSnapshots({
    required LocalDirectories directories,
    required Set<String> keepDirectories,
    Duration protectRecent = const Duration(minutes: 10),
    DateTime? now,
  }) async {
    final current = (now ?? DateTime.now()).toUtc();
    final sources = directories.sources;
    if (!await sources.exists()) return 0;
    final normalizedKeep = <String>{};
    for (final path in keepDirectories) {
      final trimmed = path.trim();
      if (trimmed.isEmpty) continue;
      normalizedKeep.add(_normalizePathForComparison(trimmed));
    }
    final rollingName = RegExp(r'^main@[0-9a-fA-F]{7,40}$');
    var removed = 0;
    try {
      await for (final entity in sources.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final name = p.basename(entity.path);
        if (!rollingName.hasMatch(name)) continue;
        if (normalizedKeep.contains(_normalizePathForComparison(entity.path))) {
          continue;
        }
        final metadata = _metadataFileForKey(directories, name);
        DateTime? verifiedAt;
        try {
          if (await metadata.exists()) {
            final decoded = jsonDecode(await metadata.readAsString());
            if (decoded is Map && decoded['verifiedAt'] is String) {
              verifiedAt = DateTime.tryParse(decoded['verifiedAt'] as String)
                  ?.toUtc();
            }
          }
        } catch (_) {
          verifiedAt = null;
        }
        if (verifiedAt == null) {
          try {
            verifiedAt = (await entity.stat()).modified.toUtc();
          } catch (_) {
            continue;
          }
        }
        if (current.difference(verifiedAt) < protectRecent) continue;
        try {
          await entity.delete(recursive: true);
          removed++;
        } catch (_) {
          continue;
        }
        try {
          if (await metadata.exists()) await metadata.delete();
        } catch (_) {
          // Best-effort metadata cleanup.
        }
      }
    } catch (_) {
      // Best-effort cleanup.
    }
    return removed;
  }

  String _normalizePathForComparison(String path) {
    final normalized = p.normalize(p.absolute(path));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  Future<List<int>> _downloadArchiveBytes({
    required http.Client client,
    required Uri uri,
    required Map<String, String> headers,
    required Duration timeout,
    LocalOperationCancellation? cancellation,
    required void Function(
      double? fraction,
      int received,
      int? total,
      double? bytesPerSecond,
    )
    onProgress,
  }) async {
    cancellation?.throwIfCancelled();
    final request = http.Request('GET', uri)..headers.addAll(headers);
    final response = await client.send(request).timeout(timeout);
    cancellation?.throwIfCancelled();
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw SourceException(
        SourceFailure.network,
        'HTTP ${response.statusCode}',
      );
    }
    final total = response.contentLength;
    final builder = BytesBuilder(copy: false);
    var received = 0;
    var lastFraction = -1.0;
    var lastReportedBytes = 0;
    final stopwatch = Stopwatch()..start();
    double? speed() {
      final elapsed = stopwatch.elapsedMicroseconds;
      if (elapsed <= 0) return null;
      return received * 1000000 / elapsed;
    }

    await for (final chunk in response.stream.timeout(timeout)) {
      cancellation?.throwIfCancelled();
      builder.add(chunk);
      received += chunk.length;
      if (total != null && total > 0) {
        final fraction = (received / total).clamp(0.0, 1.0);
        if (fraction - lastFraction >= 0.01 || received == total) {
          lastFraction = fraction;
          onProgress(fraction, received, total, speed());
        }
      } else if (received - lastReportedBytes >= 512 * 1024) {
        lastReportedBytes = received;
        onProgress(null, received, null, speed());
      }
    }
    cancellation?.throwIfCancelled();
    if (received == 0) {
      throw const SourceException(
        SourceFailure.network,
        'Empty archive response',
      );
    }
    if (total != null && total > 0 && lastFraction < 1) {
      onProgress(1, received, total, speed());
    }
    stopwatch.stop();
    return builder.takeBytes();
  }

  Future<T> _apiRequest<T>(
    http.Client client,
    Uri target,
    NetworkSettings network,
    T Function(http.Response response) parse, {
    SourceFailure? notFoundFailure,
    LocalOperationCancellation? cancellation,
  }) async {
    final routes = network.downloadRoutes(target);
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
          try {
            return parse(response);
          } on SourceException catch (error) {
            attempts.add('${route.id}: $error');
            continue;
          }
        }
        if (response.statusCode == 404) sawNotFound = true;
        attempts.add('${route.id}: HTTP ${response.statusCode}');
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (error) {
        attempts.add('${route.id}: $error');
      }
    }
    if (sawNotFound && notFoundFailure != null) {
      throw SourceException(
        notFoundFailure,
        'GitHub resource not found: $target',
        attempts: attempts,
      );
    }
    throw SourceException(
      SourceFailure.network,
      'GitHub API request failed: $target',
      attempts: attempts,
    );
  }

  dynamic _decodeJson(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      throw const SourceException(
        SourceFailure.invalidResponse,
        'Response is not valid JSON',
      );
    }
  }

  Uri? _nextLink(String? header) {
    if (header == null) return null;
    final match = RegExp(r'<([^>]+)>;\s*rel="next"').firstMatch(header);
    if (match == null) return null;
    try {
      return Uri.parse(match.group(1)!);
    } on FormatException {
      return null;
    }
  }

  Future<({String commitSha, String treeSha})> _resolveTag(
    http.Client client,
    String tag,
    NetworkSettings network, {
    LocalOperationCancellation? cancellation,
  }) async {
    final refPath =
        '/repos/$owner/$repo/git/ref/tags/${Uri.encodeComponent(tag)}';
    final refObject = await _apiRequest<Map<String, dynamic>>(
      client,
      _api(refPath),
      network,
      (response) {
        final refJson = _decodeJson(response);
        if (refJson is! Map || refJson['object'] is! Map) {
          throw const SourceException(
            SourceFailure.invalidResponse,
            'Unexpected tag reference response',
          );
        }
        return Map<String, dynamic>.from(refJson['object'] as Map);
      },
      notFoundFailure: SourceFailure.invalidTag,
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    final rawSha = refObject['sha'];
    final objectType = refObject['type'];
    if (rawSha is! String) {
      throw const SourceException(
        SourceFailure.invalidResponse,
        'Tag reference has no object sha',
      );
    }
    var objectSha = rawSha;
    if (objectType == 'tag') {
      objectSha = await _apiRequest<String>(
        client,
        _api('/repos/$owner/$repo/git/tags/$objectSha'),
        network,
        (response) {
          final tagJson = _decodeJson(response);
          final tagged = tagJson is Map ? tagJson['object'] : null;
          if (tagged is! Map || tagged['sha'] is! String) {
            throw const SourceException(
              SourceFailure.invalidResponse,
              'Annotated tag has no target commit',
            );
          }
          return tagged['sha'] as String;
        },
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
    }
    final treeSha = await _apiRequest<String>(
      client,
      _api('/repos/$owner/$repo/git/commits/$objectSha'),
      network,
      (response) {
        final commitJson = _decodeJson(response);
        final tree = commitJson is Map ? commitJson['tree'] : null;
        if (tree is! Map || tree['sha'] is! String) {
          throw const SourceException(
            SourceFailure.invalidResponse,
            'Commit has no tree sha',
          );
        }
        return tree['sha'] as String;
      },
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    return (commitSha: objectSha, treeSha: treeSha);
  }

  Future<Map<String, String>> _loadTree(
    http.Client client,
    String treeSha,
    NetworkSettings network, {
    LocalOperationCancellation? cancellation,
  }) async {
    final decoded = await _apiRequest<Map<String, dynamic>>(
      client,
      _api('/repos/$owner/$repo/git/trees/$treeSha?recursive=1'),
      network,
      (response) {
        final value = _decodeJson(response);
        if (value is! Map || value['tree'] is! List) {
          throw const SourceException(
            SourceFailure.invalidResponse,
            'Unexpected tree response',
          );
        }
        return Map<String, dynamic>.from(value);
      },
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    if (decoded['truncated'] == true) {
      throw const SourceException(
        SourceFailure.verificationFailed,
        'GitHub tree response is truncated',
      );
    }
    final expected = <String, String>{};
    for (final item in decoded['tree'] as List) {
      cancellation?.throwIfCancelled();
      if (item is! Map) continue;
      final path = item['path'];
      final type = item['type'];
      final sha = item['sha'];
      if (path is! String || sha is! String) continue;
      if (type == 'tree') continue;
      if (type == 'commit') {
        throw const SourceException(
          SourceFailure.verificationFailed,
          'Submodules are not supported',
        );
      }
      if (type != 'blob') {
        throw SourceException(
          SourceFailure.verificationFailed,
          'Unsupported tree entry type: $type',
        );
      }
      expected[path] = sha;
    }
    return expected;
  }

  Future<int> _extractAndVerify({
    required List<int> archiveBytes,
    required Directory targetDirectory,
    required Map<String, String> expectedFiles,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(archiveBytes, verify: true);
    } catch (error) {
      throw SourceException(
        SourceFailure.extractionFailed,
        'Invalid zip archive: $error',
      );
    }

    final entries = <({String root, String path, Uint8List bytes})>[];
    String? rootPrefix;
    for (final entry in archive) {
      cancellation?.throwIfCancelled();
      if (!entry.isFile) continue;
      final normalized = entry.name.replaceAll('\\', '/');
      final segments = normalized.split('/');
      if (segments.isEmpty || segments.first.isEmpty) {
        throw SourceException(
          SourceFailure.extractionFailed,
          'Invalid archive entry: ${entry.name}',
        );
      }
      final root = segments.first;
      if (rootPrefix == null) {
        rootPrefix = root;
      } else if (root != rootPrefix) {
        throw SourceException(
          SourceFailure.extractionFailed,
          'Archive contains multiple root directories',
        );
      }
      final relativeSegments = segments.skip(1).toList();
      if (relativeSegments.isEmpty ||
          relativeSegments.any(
            (segment) => segment.isEmpty || segment == '.' || segment == '..',
          )) {
        throw SourceException(
          SourceFailure.extractionFailed,
          'Unsafe archive entry: ${entry.name}',
        );
      }
      final relativePath = relativeSegments.join('/');
      final expectedSha = expectedFiles[relativePath];
      if (expectedSha == null) {
        throw SourceException(
          SourceFailure.verificationFailed,
          'Unexpected file in archive: $relativePath',
        );
      }
      final bytes = entry.content;
      if (_gitBlobSha1(bytes) != expectedSha.toLowerCase()) {
        throw SourceException(
          SourceFailure.verificationFailed,
          'Content hash mismatch: $relativePath',
        );
      }
      entries.add((root: root, path: relativePath, bytes: bytes));
    }
    if (entries.isEmpty) {
      throw const SourceException(
        SourceFailure.extractionFailed,
        'Archive contains no files',
      );
    }
    if (entries.length != expectedFiles.length) {
      throw const SourceException(
        SourceFailure.verificationFailed,
        'Archive file count does not match tree',
      );
    }
    final seen = <String>{};
    for (final entry in entries) {
      cancellation?.throwIfCancelled();
      if (!seen.add(entry.path)) {
        throw SourceException(
          SourceFailure.extractionFailed,
          'Duplicate archive entry: ${entry.path}',
        );
      }
      final file = File(
        p.joinAll([targetDirectory.path, ...entry.path.split('/')]),
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(entry.bytes, flush: true);
    }
    if (seen.length != expectedFiles.length) {
      throw const SourceException(
        SourceFailure.verificationFailed,
        'Archive is missing files from the tree',
      );
    }
    return entries.length;
  }

  Future<void> _promoteDirectory(
    Directory source,
    Directory destination, {
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    Directory? backup;
    if (await destination.exists()) {
      backup = Directory(
        '${destination.path}.old-${DateTime.now().microsecondsSinceEpoch}',
      );
      await destination.rename(backup.path);
    }
    try {
      cancellation?.throwIfCancelled();
      await source.rename(destination.path);
    } on LocalInstanceCancelledException {
      if (backup != null && await backup.exists()) {
        try {
          await backup.rename(destination.path);
        } catch (_) {
          // Best-effort rollback on cancellation.
        }
      }
      rethrow;
    } catch (error) {
      if (backup != null && await backup.exists()) {
        try {
          await backup.rename(destination.path);
        } catch (_) {
          // Keep the original error.
        }
      }
      throw SourceException(
        SourceFailure.extractionFailed,
        'Failed to promote snapshot: $error',
      );
    }
    if (backup != null) {
      try {
        await backup.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }

  String _gitBlobSha1(List<int> bytes) {
    final header = utf8.encode('blob ${bytes.length}\u0000');
    final digest = sha1.convert(<int>[...header, ...bytes]);
    return digest.toString();
  }

  File _metadataFileForKey(LocalDirectories directories, String key) {
    return File(
      p.join(
        directories.sources.path,
        '.metadata',
        '${Uri.encodeComponent(key)}.json',
      ),
    );
  }

  String _snapshotMetadataKey(SourceSnapshot snapshot) {
    if (isRollingVersionTag(snapshot.tag) &&
        snapshot.commitSha.trim().isNotEmpty) {
      return rollingSnapshotKey(snapshot.commitSha);
    }
    return snapshot.tag;
  }

  Future<void> _writeMetadata(
    LocalDirectories directories,
    SourceSnapshot snapshot,
  ) async {
    final file = _metadataFileForKey(
      directories,
      _snapshotMetadataKey(snapshot),
    );
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    final payload = <String, Object?>{
      'schema': _schemaVersion,
      'tag': snapshot.tag,
      'commitSha': snapshot.commitSha,
      'treeSha': snapshot.treeSha,
      'directory': snapshot.directory,
      'routeId': snapshot.routeId,
      'verifiedAt': snapshot.verifiedAt.toIso8601String(),
      'fileCount': snapshot.fileCount,
      'archiveSha256': snapshot.archiveSha256,
      if (isRollingVersionTag(snapshot.tag)) 'sourceKind': 'branch',
    };
    await temp.writeAsString(jsonEncode(payload), flush: true);
    if (await file.exists()) await file.delete();
    await temp.rename(file.path);
  }

  SourceSnapshot _snapshotFromJson(Map<String, dynamic> json) {
    final tag = json['tag'];
    final commitSha = json['commitSha'];
    final treeSha = json['treeSha'];
    final directory = json['directory'];
    final routeId = json['routeId'];
    final verifiedAt = json['verifiedAt'];
    final fileCount = json['fileCount'];
    final archiveSha256 = json['archiveSha256'];
    if (json['schema'] != _schemaVersion ||
        tag is! String ||
        commitSha is! String ||
        treeSha is! String ||
        directory is! String ||
        routeId is! String ||
        verifiedAt is! String ||
        fileCount is! int ||
        archiveSha256 is! String) {
      throw const FormatException('Invalid source snapshot metadata');
    }
    return SourceSnapshot(
      tag: tag,
      commitSha: commitSha,
      treeSha: treeSha,
      directory: directory,
      routeId: routeId,
      verifiedAt: DateTime.parse(verifiedAt),
      fileCount: fileCount,
      archiveSha256: archiveSha256,
    );
  }
}
