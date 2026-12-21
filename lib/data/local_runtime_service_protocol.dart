import 'dart:convert';

import '../models/local_deployment_progress.dart';
import 'local_data_archive.dart';
import 'local_instance_runtime.dart';
import 'release_assets.dart';
import 'source_repository.dart';

/// Command-line flag used to start the desktop local runtime service process.
const runtimeServiceFlag = '--local-runtime-service';
const runtimeServiceEnvVar = 'OLIVOS_LOCAL_RUNTIME_SERVICE';

/// File in the app data directory advertising the running service endpoint.
const runtimeServiceDiscoveryFileName = 'local-runtime-service.json';
const runtimeServiceProtocolVersion = 1;
const runtimeServiceCancelledCode = 'cancelled';

class RuntimeServiceDiscovery {
  const RuntimeServiceDiscovery({
    required this.port,
    required this.token,
    required this.pid,
  });

  final int port;
  final String token;
  final int pid;

  Uri get webSocketUri => Uri.parse('ws://127.0.0.1:$port/ws');

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'version': runtimeServiceProtocolVersion,
      'port': port,
      'token': token,
      'pid': pid,
    };
  }

  static RuntimeServiceDiscovery? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['version'];
    final port = raw['port'];
    final token = raw['token'];
    final pid = raw['pid'];
    if (version != runtimeServiceProtocolVersion ||
        port is! int ||
        port <= 0 ||
        port > 65535 ||
        token is! String ||
        token.isEmpty ||
        pid is! int) {
      return null;
    }
    return RuntimeServiceDiscovery(port: port, token: token, pid: pid);
  }
}

Map<String, Object?> encodeProgress(LocalDeploymentProgress progress) {
  return <String, Object?>{
    'steps': [
      for (final state in progress.steps)
        <String, Object?>{
          'step': state.step.name,
          'status': state.status.name,
          if (state.progress != null) 'progress': state.progress,
          if (state.detail != null) 'detail': state.detail,
        },
    ],
    if (progress.currentStep != null) 'currentStep': progress.currentStep!.name,
    if (progress.currentProgress != null)
      'currentProgress': progress.currentProgress,
    if (progress.overallProgress != null)
      'overallProgress': progress.overallProgress,
    if (progress.detail != null) 'detail': progress.detail,
  };
}

LocalDeploymentProgress decodeProgress(Object? raw) {
  final map = raw is Map ? Map<String, dynamic>.from(raw) : const {};
  final rawSteps = map['steps'];
  final steps = <LocalDeploymentStepState>[];
  if (rawSteps is List) {
    for (final item in rawSteps) {
      if (item is! Map) continue;
      final stepName = item['step'];
      final statusName = item['status'];
      final step = _stepFromName(stepName);
      final status = _stepStatusFromName(statusName);
      if (step == null || status == null) continue;
      steps.add(
        LocalDeploymentStepState(
          step: step,
          status: status,
          progress: (item['progress'] as num?)?.toDouble(),
          detail: item['detail'] as String?,
        ),
      );
    }
  }
  return LocalDeploymentProgress(
    steps: steps,
    currentStep: _stepFromName(map['currentStep']),
    currentProgress: (map['currentProgress'] as num?)?.toDouble(),
    overallProgress: (map['overallProgress'] as num?)?.toDouble(),
    detail: map['detail'] as String?,
  );
}

LocalDeploymentStep? _stepFromName(Object? value) {
  if (value is! String) return null;
  for (final step in LocalDeploymentStep.values) {
    if (step.name == value) return step;
  }
  return null;
}

LocalDeploymentStepStatus? _stepStatusFromName(Object? value) {
  if (value is! String) return null;
  for (final status in LocalDeploymentStepStatus.values) {
    if (status.name == value) return status;
  }
  return null;
}

Map<String, Object?> encodeLocalInstanceState(LocalInstanceState state) {
  return <String, Object?>{
    'status': state.status.name,
    if (state.message != null) 'message': state.message,
    if (state.error != null) 'error': state.error,
    if (state.pid != null) 'pid': state.pid,
    if (state.startedAt != null)
      'startedAt': state.startedAt!.toIso8601String(),
  };
}

LocalInstanceState decodeLocalInstanceState(Object? raw) {
  final map = raw is Map ? Map<String, dynamic>.from(raw) : const {};
  final rawStatus = map['status'];
  var status = LocalInstanceStateStatus.stopped;
  for (final candidate in LocalInstanceStateStatus.values) {
    if (candidate.name == rawStatus) {
      status = candidate;
      break;
    }
  }
  final startedAt = map['startedAt'];
  return LocalInstanceState(
    status: status,
    message: map['message'] as String?,
    error: map['error'] as String?,
    pid: map['pid'] is int ? map['pid'] as int : null,
    startedAt: startedAt is String ? DateTime.tryParse(startedAt) : null,
  );
}

Map<String, Object?> encodeSourceSnapshot(SourceSnapshot snapshot) {
  return <String, Object?>{
    'tag': snapshot.tag,
    'commitSha': snapshot.commitSha,
    'treeSha': snapshot.treeSha,
    'directory': snapshot.directory,
    'routeId': snapshot.routeId,
    'verifiedAt': snapshot.verifiedAt.toIso8601String(),
    'fileCount': snapshot.fileCount,
    'archiveSha256': snapshot.archiveSha256,
  };
}

SourceSnapshot decodeSourceSnapshot(Object? raw) {
  final map = raw is Map ? Map<String, dynamic>.from(raw) : const {};
  return SourceSnapshot(
    tag: map['tag'] as String? ?? '',
    commitSha: map['commitSha'] as String? ?? '',
    treeSha: map['treeSha'] as String? ?? '',
    directory: map['directory'] as String? ?? '',
    routeId: map['routeId'] as String? ?? '',
    verifiedAt:
        DateTime.tryParse(map['verifiedAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    fileCount: map['fileCount'] is int ? map['fileCount'] as int : 0,
    archiveSha256: map['archiveSha256'] as String? ?? '',
  );
}

Map<String, Object?> encodeReleaseExecutableInfo(ReleaseExecutableInfo info) {
  return <String, Object?>{
    'tag': info.tag,
    'assetName': info.assetName,
    'sha256Digest': info.sha256Digest,
    'size': info.size,
    'routeId': info.routeId,
    'executablePath': info.executablePath,
  };
}

ReleaseExecutableInfo? decodeReleaseExecutableInfo(Object? raw) {
  if (raw is! Map) return null;
  final map = Map<String, dynamic>.from(raw);
  final tag = map['tag'];
  final assetName = map['assetName'];
  final sha256Digest = map['sha256Digest'];
  final size = map['size'];
  final routeId = map['routeId'];
  final executablePath = map['executablePath'];
  if (tag is! String ||
      assetName is! String ||
      sha256Digest is! String ||
      size is! int ||
      routeId is! String ||
      executablePath is! String) {
    return null;
  }
  return ReleaseExecutableInfo(
    tag: tag,
    assetName: assetName,
    sha256Digest: sha256Digest,
    size: size,
    routeId: routeId,
    executablePath: executablePath,
  );
}

Map<String, Object?> encodeInstanceArchiveInfo(LocalInstanceArchiveInfo info) {
  return <String, Object?>{
    'archivePath': info.archivePath,
    'manifest': info.manifest.toJson(),
    'fileCount': info.fileCount,
    'totalBytes': info.totalBytes,
    'skippedCount': info.skippedCount,
    'files': info.files,
  };
}

LocalInstanceArchiveInfo decodeInstanceArchiveInfo(Object? raw) {
  if (raw is! Map) {
    throw const FormatException('Invalid archive info');
  }
  final map = Map<String, dynamic>.from(raw);
  final archivePath = map['archivePath'];
  final manifestRaw = map['manifest'];
  final fileCount = map['fileCount'];
  final totalBytes = map['totalBytes'];
  final skippedCount = map['skippedCount'];
  final filesRaw = map['files'];
  if (archivePath is! String ||
      manifestRaw is! Map ||
      fileCount is! int ||
      totalBytes is! int ||
      skippedCount is! int) {
    throw const FormatException('Invalid archive info');
  }
  var manifestMap = Map<String, dynamic>.from(manifestRaw);
  // Normalize JSON-decoded numeric types just in case.
  manifestMap = <String, dynamic>{
    ...manifestMap,
    'version': manifestMap['version'] is int
        ? manifestMap['version']
        : int.tryParse('${manifestMap['version']}'),
  };
  final files = <String>[];
  if (filesRaw is List) {
    for (final item in filesRaw) {
      if (item is String) files.add(item);
    }
  }
  return LocalInstanceArchiveInfo(
    archivePath: archivePath,
    manifest: LocalInstanceArchiveManifest.fromJson(manifestMap),
    fileCount: fileCount,
    totalBytes: totalBytes,
    skippedCount: skippedCount,
    files: files,
  );
}

String encodeJsonMessage(Map<String, Object?> message) => jsonEncode(message);

Map<String, dynamic>? decodeJsonMessage(Object? raw) {
  if (raw is! String) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } catch (_) {
    return null;
  }
}
