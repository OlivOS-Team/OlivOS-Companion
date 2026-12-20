import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/app_update_target.dart';
import '../core/semantic_version.dart';
import '../models/app_update_settings.dart';
import '../models/network_settings.dart';
import 'network_client.dart';

class AppUpdateException implements Exception {
  const AppUpdateException(this.message, {this.attempts = const <String>[]});

  final String message;
  final List<String> attempts;

  @override
  String toString() =>
      attempts.isEmpty ? message : '$message (${attempts.join('; ')})';
}

class AppReleaseAsset {
  const AppReleaseAsset({
    required this.name,
    required this.size,
    required this.sha256Digest,
    required this.downloadUri,
  });

  final String name;
  final int size;
  final String? sha256Digest;
  final Uri downloadUri;
}

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.publishedAt,
    required this.prerelease,
    required this.semanticVersion,
    required this.assets,
  });

  final String tagName;
  final String version;
  final String name;
  final String body;
  final Uri htmlUrl;
  final DateTime? publishedAt;
  final bool prerelease;
  final SemanticVersion semanticVersion;
  final List<AppReleaseAsset> assets;

  AppReleaseAsset? assetNamed(String name) {
    for (final asset in assets) {
      if (asset.name == name) return asset;
    }
    return null;
  }
}

class AppUpdateDownloadResult {
  const AppUpdateDownloadResult({
    required this.path,
    required this.sha256Digest,
    required this.size,
  });

  final String path;
  final String sha256Digest;
  final int size;
}

typedef AppUpdateDownloadProgress = void Function(
  int received,
  int? total,
  double? bytesPerSecond,
);
typedef AppUpdateClientProvider = Future<http.Client> Function(
  NetworkSettings settings,
);

class AppReleaseRepository {
  AppReleaseRepository({
    http.Client? client,
    AppUpdateClientProvider? clientProvider,
    this.owner = 'OlivOS-Team',
    this.repo = 'OlivOS-Companion',
    String apiBase = 'https://api.github.com',
    this.requestTimeout = const Duration(seconds: 30),
    AppUpdateTarget? target,
  }) : _clientOverride = client,
       _clientProvider = clientProvider ?? NetworkClientFactory.create,
       apiBase = apiBase.replaceAll(RegExp(r'/+$'), ''),
       target = target ?? detectAppUpdateTarget();

  final http.Client? _clientOverride;
  final AppUpdateClientProvider _clientProvider;
  final String owner;
  final String repo;
  final String apiBase;
  final Duration requestTimeout;
  final AppUpdateTarget target;

  Map<String, String> get _apiHeaders => const <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'OlivOS-Companion',
  };

  Map<String, String> get _downloadHeaders => const <String, String>{
    'User-Agent': 'OlivOS-Companion',
  };

  Uri get releasesPageUrl =>
      Uri.parse('https://github.com/$owner/$repo/releases');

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

  Future<AppReleaseInfo?> fetchLatestRelease({
    required AppUpdateChannel channel,
    NetworkSettings network = const NetworkSettings(),
  }) {
    return _withClient(network, (client) async {
      final targetUri = Uri.parse(
        '$apiBase/repos/$owner/$repo/releases?per_page=50',
      );
      final routes = network.downloadRoutes(
        targetUri,
        variables: <String, String>{'owner': owner, 'repo': repo},
      );
      final attempts = <String>[];
      var sawNotFound = false;
      for (final route in routes) {
        try {
          final response = await client
              .get(route.uri, headers: _apiHeaders)
              .timeout(requestTimeout);
          if (response.statusCode == 404) {
            sawNotFound = true;
            attempts.add('${route.id}: HTTP 404');
            continue;
          }
          if (response.statusCode != 200) {
            attempts.add('${route.id}: HTTP ${response.statusCode}');
            continue;
          }
          try {
            return _parseReleases(response.bodyBytes, channel);
          } on AppUpdateException catch (error) {
            attempts.add('${route.id}: ${error.message}');
            continue;
          }
        } catch (error) {
          attempts.add('${route.id}: $error');
          continue;
        }
      }
      if (sawNotFound && attempts.every((entry) => entry.contains('404'))) {
        throw const AppUpdateException('GitHub 未找到发布版本');
      }
      throw AppUpdateException('检查更新失败', attempts: attempts);
    });
  }

  AppReleaseInfo? _parseReleases(
    List<int> bodyBytes,
    AppUpdateChannel channel,
  ) {
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bodyBytes));
    } catch (_) {
      throw const AppUpdateException('更新信息响应不是有效的 JSON');
    }
    if (decoded is! List) {
      throw const AppUpdateException('更新信息响应格式无效');
    }
    AppReleaseInfo? best;
    for (final item in decoded) {
      if (item is! Map) continue;
      final release = Map<String, dynamic>.from(item);
      if (release['draft'] == true) continue;
      final rawTag = release['tag_name'];
      if (rawTag is! String || rawTag.trim().isEmpty) continue;
      final tag = rawTag.trim();
      final version = tag.replaceFirst(RegExp(r'^[vV]'), '');
      final semantic = SemanticVersion.tryParse(version);
      if (semantic == null) continue;
      final prerelease = release['prerelease'] == true || version.contains('-');
      if (channel == AppUpdateChannel.stable && prerelease) continue;
      final assetsRaw = release['assets'];
      final assets = <AppReleaseAsset>[];
      if (assetsRaw is List) {
        for (final assetRaw in assetsRaw) {
          if (assetRaw is! Map) continue;
          final assetMap = Map<String, dynamic>.from(assetRaw);
          final name = assetMap['name'];
          final size = assetMap['size'];
          final urlRaw = assetMap['browser_download_url'];
          if (name is! String || name.trim().isEmpty) continue;
          if (size is! int || size <= 0) continue;
          final url = urlRaw is String ? Uri.tryParse(urlRaw) : null;
          if (url == null || url.scheme != 'https' || url.host.isEmpty) {
            continue;
          }
          final digestRaw = assetMap['digest'];
          String? sha;
          if (digestRaw is String) {
            final match = RegExp(r'^sha256:([0-9a-fA-F]{64})$')
                .firstMatch(digestRaw.trim());
            if (match != null) sha = match.group(1)!.toLowerCase();
          }
          assets.add(
            AppReleaseAsset(
              name: name.trim(),
              size: size,
              sha256Digest: sha,
              downloadUri: url,
            ),
          );
        }
      }
      final htmlRaw = release['html_url'];
      Uri? htmlUrl = htmlRaw is String ? Uri.tryParse(htmlRaw) : null;
      if (htmlUrl == null ||
          htmlUrl.scheme != 'https' ||
          htmlUrl.host.isEmpty) {
        htmlUrl = Uri.parse(
          'https://github.com/$owner/$repo/releases/tag/'
          '${Uri.encodeComponent(tag)}',
        );
      }
      final releaseName = release['name'];
      final releaseBody = release['body'];
      final publishedRaw = release['published_at'];
      final publishedAt = publishedRaw is String
          ? DateTime.tryParse(publishedRaw)
          : null;
      final parsed = AppReleaseInfo(
        tagName: tag,
        version: version,
        name: releaseName is String ? releaseName : '',
        body: releaseBody is String ? releaseBody : '',
        htmlUrl: htmlUrl,
        publishedAt: publishedAt,
        prerelease: prerelease,
        semanticVersion: semantic,
        assets: List<AppReleaseAsset>.unmodifiable(assets),
      );
      if (best == null || _isNewer(parsed, best)) {
        best = parsed;
      }
    }
    return best;
  }

  bool _isNewer(AppReleaseInfo candidate, AppReleaseInfo current) {
    final comparison = candidate.semanticVersion.compareTo(
      current.semanticVersion,
    );
    if (comparison != 0) return comparison > 0;
    final candidateTime = candidate.publishedAt;
    final currentTime = current.publishedAt;
    if (candidateTime != null && currentTime != null) {
      return candidateTime.isAfter(currentTime);
    }
    return false;
  }

  /// Selects the release asset for the current install target.
  ///
  /// Windows portable / macOS / Linux / iOS never download in-app; Android
  /// full and remote builds strictly match their own asset prefix.
  AppReleaseAsset? matchTargetAsset(AppReleaseInfo release) {
    final candidates = <String>[];
    switch (target.type) {
      case AppUpdateTargetType.windowsInstaller:
        candidates.add(
          'olivos-companion-${release.version}-windows-setup-x64.exe',
        );
      case AppUpdateTargetType.androidFull:
      case AppUpdateTargetType.androidRemote:
        final prefix = target.type == AppUpdateTargetType.androidRemote
            ? 'olivos-companion-remote'
            : 'olivos-companion';
        final abiName = switch (target.abi) {
          Abi.androidArm64 => 'arm64-v8a',
          Abi.androidArm => 'armeabi-v7a',
          Abi.androidX64 => 'x86_64',
          _ => null,
        };
        if (abiName != null) {
          candidates.add('$prefix-${release.version}-android-$abiName.apk');
        }
        candidates.add('$prefix-${release.version}-android-universal.apk');
      case AppUpdateTargetType.windowsPortable:
      case AppUpdateTargetType.macos:
      case AppUpdateTargetType.linux:
      case AppUpdateTargetType.ios:
      case AppUpdateTargetType.unsupported:
        return null;
    }
    for (final name in candidates) {
      final asset = release.assetNamed(name);
      if (asset != null) return asset;
    }
    return null;
  }

  Future<AppUpdateDownloadResult> downloadAsset({
    required AppReleaseInfo release,
    required AppReleaseAsset asset,
    required String destinationDirectory,
    NetworkSettings network = const NetworkSettings(),
    AppUpdateDownloadProgress? onProgress,
  }) {
    return _withClient(network, (client) async {
      final digest = await _resolveDigest(
        client: client,
        release: release,
        asset: asset,
        network: network,
      );
      final fileName = asset.name;
      if (fileName.isEmpty ||
          fileName.contains('/') ||
          fileName.contains('\\') ||
          fileName == '.' ||
          fileName == '..') {
        throw const AppUpdateException('更新包文件名无效');
      }
      final dir = Directory(p.normalize(p.absolute(destinationDirectory)));
      await dir.create(recursive: true);
      final finalPath = p.join(dir.path, fileName);
      final routes = network.downloadRoutes(
        asset.downloadUri,
        variables: <String, String>{
          'owner': owner,
          'repo': repo,
          'tag': release.tagName,
          'asset': asset.name,
        },
      );
      final attempts = <String>[];
      for (final route in routes) {
        final temp = File(
          p.join(
            dir.path,
            '.$fileName.download-$pid-${DateTime.now().microsecondsSinceEpoch}.tmp',
          ),
        );
        IOSink? sink;
        try {
          final request = http.Request('GET', route.uri)
            ..headers.addAll(_downloadHeaders);
          final response = await client.send(request).timeout(requestTimeout);
          if (response.statusCode != 200) {
            await response.stream.drain<void>();
            throw AppUpdateException('HTTP ${response.statusCode}');
          }
          sink = temp.openWrite();
          final digestSink = _DigestSink();
          final hashInput = sha256.startChunkedConversion(digestSink);
          var received = 0;
          var lastFraction = -1.0;
          var lastReportedBytes = 0;
          final stopwatch = Stopwatch()..start();
          double? speed() {
            final elapsed = stopwatch.elapsedMicroseconds;
            if (elapsed <= 0) return null;
            return received * 1000000 / elapsed;
          }

          await for (final chunk in response.stream.timeout(requestTimeout)) {
            sink.add(chunk);
            hashInput.add(chunk);
            received += chunk.length;
            final total = asset.size > 0 ? asset.size : response.contentLength;
            if (total != null && total > 0) {
              final fraction = (received / total).clamp(0.0, 1.0);
              if (fraction - lastFraction >= 0.01 || received == total) {
                lastFraction = fraction;
                onProgress?.call(received, total, speed());
              }
            } else if (received - lastReportedBytes >= 512 * 1024) {
              lastReportedBytes = received;
              onProgress?.call(received, null, speed());
            }
          }
          await sink.flush();
          await sink.close();
          sink = null;
          hashInput.close();
          stopwatch.stop();
          if (asset.size > 0 && received != asset.size) {
            throw AppUpdateException('更新包大小不一致：期望 ${asset.size}，实际 $received');
          }
          final actualDigest = digestSink.value?.toString().toLowerCase();
          if (actualDigest != digest) {
            throw const AppUpdateException('更新包 SHA-256 校验失败');
          }
          try {
            await temp.rename(finalPath);
          } catch (_) {
            final existing = File(finalPath);
            if (await existing.exists()) await existing.delete();
            await temp.rename(finalPath);
          }
          onProgress?.call(
            received,
            asset.size > 0 ? asset.size : received,
            null,
          );
          return AppUpdateDownloadResult(
            path: finalPath,
            sha256Digest: digest,
            size: received,
          );
        } catch (error) {
          attempts.add(
            '${route.id}: ${error is AppUpdateException ? error.message : error}',
          );
          try {
            await sink?.close();
          } catch (_) {
            // Ignore cleanup errors.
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
      throw AppUpdateException(
        '更新包下载失败：${attempts.isEmpty ? '没有可用下载路线' : attempts.last}',
        attempts: attempts,
      );
    });
  }

  Future<String> _resolveDigest({
    required http.Client client,
    required AppReleaseInfo release,
    required AppReleaseAsset asset,
    required NetworkSettings network,
  }) async {
    final existing = asset.sha256Digest;
    if (existing != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(existing)) {
      return existing;
    }
    final sidecar = release.assetNamed('${asset.name}.sha256');
    if (sidecar == null) {
      throw const AppUpdateException('更新包缺少 SHA-256 校验信息');
    }
    final routes = network.downloadRoutes(
      sidecar.downloadUri,
      variables: <String, String>{
        'owner': owner,
        'repo': repo,
        'tag': release.tagName,
        'asset': sidecar.name,
      },
    );
    final attempts = <String>[];
    for (final route in routes) {
      try {
        final response = await client
            .get(route.uri, headers: _downloadHeaders)
            .timeout(requestTimeout);
        if (response.statusCode != 200) {
          attempts.add('${route.id}: HTTP ${response.statusCode}');
          continue;
        }
        final text = utf8.decode(response.bodyBytes, allowMalformed: true);
        final match = RegExp(r'\b([0-9a-fA-F]{64})\b').firstMatch(text);
        if (match == null) {
          attempts.add('${route.id}: 校验文件格式无效');
          continue;
        }
        return match.group(1)!.toLowerCase();
      } catch (error) {
        attempts.add('${route.id}: $error');
      }
    }
    throw AppUpdateException('无法获取更新包校验文件', attempts: attempts);
  }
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
