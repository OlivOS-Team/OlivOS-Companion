import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/local_paths.dart';
import '../models/network_settings.dart';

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
class SourceRepository {
  SourceRepository({
    http.Client? client,
    this.owner = 'OlivOS-Team',
    this.repo = 'OlivOS',
    String apiBase = 'https://api.github.com',
    this.requestTimeout = const Duration(seconds: 90),
  }) : _client = client ?? http.Client(),
       apiBase = apiBase.replaceAll(RegExp(r'/+$'), '');

  static const _schemaVersion = 1;

  final http.Client _client;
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

  Future<List<SourceTagInfo>> listTags() async {
    final tags = <SourceTagInfo>[];
    Uri? next = _api('/repos/$owner/$repo/tags?per_page=100');
    var pages = 0;
    while (next != null && pages < 10) {
      pages++;
      final response = await _get(next, headers: _apiHeaders);
      if (response.statusCode != 200) {
        throw SourceException(
          SourceFailure.network,
          'Failed to list tags (${response.statusCode})',
        );
      }
      final decoded = _decodeJson(response);
      if (decoded is! List) {
        throw const SourceException(
          SourceFailure.invalidResponse,
          'Unexpected tags response',
        );
      }
      for (final item in decoded) {
        if (item is! Map) continue;
        final name = item['name'];
        if (name is! String || name.trim().isEmpty) continue;
        final commit = item['commit'];
        final sha = commit is Map && commit['sha'] is String
            ? commit['sha'] as String
            : null;
        tags.add(SourceTagInfo(name: name, commitSha: sha));
      }
      next = _nextLink(response.headers['link']);
    }
    return tags;
  }

  SourceSnapshot? readCachedSnapshot({
    required String tag,
    required LocalDirectories directories,
  }) {
    try {
      final metadata = _metadataFile(directories, tag);
      if (!metadata.existsSync()) return null;
      final decoded = jsonDecode(metadata.readAsStringSync());
      if (decoded is! Map) return null;
      final snapshot = _snapshotFromJson(Map<String, dynamic>.from(decoded));
      if (snapshot.tag != tag) return null;
      if (!Directory(snapshot.directory).existsSync()) return null;
      return snapshot;
    } catch (_) {
      return null;
    }
  }

  Future<SourceSnapshot> ensureSnapshot({
    required String tag,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    void Function(String message)? onProgress,
  }) async {
    final trimmedTag = tag.trim();
    if (trimmedTag.isEmpty) {
      throw const SourceException(
        SourceFailure.invalidTag,
        'Source tag must not be empty',
      );
    }
    final cached = readCachedSnapshot(
      tag: trimmedTag,
      directories: directories,
    );
    if (cached != null) return cached;

    onProgress?.call('Resolving tag $trimmedTag');
    final resolved = await _resolveTag(trimmedTag);
    onProgress?.call('Loading file tree');
    final expectedFiles = await _loadTree(resolved.treeSha);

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
      onProgress?.call('Downloading $trimmedTag via ${route.name}');
      Directory? tempDirectory;
      try {
        final response = await _get(
          route.uri,
          headers: _downloadHeaders,
          allowBadStatus: true,
        );
        if (response.statusCode != 200) {
          throw SourceException(
            SourceFailure.network,
            'HTTP ${response.statusCode}',
          );
        }
        final archiveBytes = response.bodyBytes;
        if (archiveBytes.isEmpty) {
          throw const SourceException(
            SourceFailure.network,
            'Empty archive response',
          );
        }
        await directories.sources.create(recursive: true);
        tempDirectory = await Directory(
          p.join(
            directories.sources.path,
            '.tmp-$trimmedTag-${DateTime.now().microsecondsSinceEpoch}',
          ),
        ).create(recursive: true);

        final fileCount = await _extractAndVerify(
          archiveBytes: archiveBytes,
          targetDirectory: tempDirectory,
          expectedFiles: expectedFiles,
        );

        final finalDirectory = Directory(
          p.join(directories.sources.path, trimmedTag),
        );
        await _promoteDirectory(tempDirectory, finalDirectory);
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
        await _writeMetadata(directories, snapshot);
        return snapshot;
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
  }

  Future<http.Response> _get(
    Uri uri, {
    required Map<String, String> headers,
    bool allowBadStatus = false,
  }) async {
    try {
      final response = await _client
          .get(uri, headers: headers)
          .timeout(requestTimeout);
      if (!allowBadStatus && response.statusCode != 200) {
        throw SourceException(
          SourceFailure.network,
          'HTTP ${response.statusCode} for $uri',
        );
      }
      return response;
    } on SourceException {
      rethrow;
    } catch (error) {
      throw SourceException(SourceFailure.network, '$error');
    }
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

  Future<({String commitSha, String treeSha})> _resolveTag(String tag) async {
    final refPath =
        '/repos/$owner/$repo/git/ref/tags/${Uri.encodeComponent(tag)}';
    var response = await _get(_api(refPath), headers: _apiHeaders);
    if (response.statusCode == 404) {
      throw SourceException(SourceFailure.invalidTag, 'Tag not found: $tag');
    }
    if (response.statusCode != 200) {
      throw SourceException(
        SourceFailure.network,
        'Failed to resolve tag (${response.statusCode})',
      );
    }
    final refJson = _decodeJson(response);
    if (refJson is! Map || refJson['object'] is! Map) {
      throw const SourceException(
        SourceFailure.invalidResponse,
        'Unexpected tag reference response',
      );
    }
    final refObject = Map<String, dynamic>.from(refJson['object'] as Map);
    var objectSha = refObject['sha'];
    final objectType = refObject['type'];
    if (objectSha is! String) {
      throw const SourceException(
        SourceFailure.invalidResponse,
        'Tag reference has no object sha',
      );
    }
    if (objectType == 'tag') {
      response = await _get(
        _api('/repos/$owner/$repo/git/tags/$objectSha'),
        headers: _apiHeaders,
      );
      if (response.statusCode != 200) {
        throw SourceException(
          SourceFailure.network,
          'Failed to resolve annotated tag (${response.statusCode})',
        );
      }
      final tagJson = _decodeJson(response);
      final tagged = tagJson is Map ? tagJson['object'] : null;
      if (tagged is! Map || tagged['sha'] is! String) {
        throw const SourceException(
          SourceFailure.invalidResponse,
          'Annotated tag has no target commit',
        );
      }
      objectSha = tagged['sha'] as String;
    }
    final commitResponse = await _get(
      _api('/repos/$owner/$repo/git/commits/$objectSha'),
      headers: _apiHeaders,
    );
    if (commitResponse.statusCode != 200) {
      throw SourceException(
        SourceFailure.network,
        'Failed to read commit (${commitResponse.statusCode})',
      );
    }
    final commitJson = _decodeJson(commitResponse);
    final tree = commitJson is Map ? commitJson['tree'] : null;
    if (tree is! Map || tree['sha'] is! String) {
      throw const SourceException(
        SourceFailure.invalidResponse,
        'Commit has no tree sha',
      );
    }
    return (commitSha: objectSha, treeSha: tree['sha'] as String);
  }

  Future<Map<String, String>> _loadTree(String treeSha) async {
    final response = await _get(
      _api('/repos/$owner/$repo/git/trees/$treeSha?recursive=1'),
      headers: _apiHeaders,
    );
    if (response.statusCode != 200) {
      throw SourceException(
        SourceFailure.network,
        'Failed to load tree (${response.statusCode})',
      );
    }
    final decoded = _decodeJson(response);
    if (decoded is! Map || decoded['tree'] is! List) {
      throw const SourceException(
        SourceFailure.invalidResponse,
        'Unexpected tree response',
      );
    }
    if (decoded['truncated'] == true) {
      throw const SourceException(
        SourceFailure.verificationFailed,
        'GitHub tree response is truncated',
      );
    }
    final expected = <String, String>{};
    for (final item in decoded['tree'] as List) {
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
  }) async {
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
    Directory destination,
  ) async {
    Directory? backup;
    if (await destination.exists()) {
      backup = Directory(
        '${destination.path}.old-${DateTime.now().microsecondsSinceEpoch}',
      );
      await destination.rename(backup.path);
    }
    try {
      await source.rename(destination.path);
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

  File _metadataFile(LocalDirectories directories, String tag) {
    return File(
      p.join(
        directories.sources.path,
        '.metadata',
        '${Uri.encodeComponent(tag)}.json',
      ),
    );
  }

  Future<void> _writeMetadata(
    LocalDirectories directories,
    SourceSnapshot snapshot,
  ) async {
    final file = _metadataFile(directories, snapshot.tag);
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
