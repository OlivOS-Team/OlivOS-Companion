import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/release_assets.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

const _tag = '1.0.8-beta.10';

LocalDirectories _directories(Directory root) {
  return LocalDirectories(
    root: root,
    sources: Directory(p.join(root.path, 'sources')),
    instances: Directory(p.join(root.path, 'instances')),
    runtimes: Directory(p.join(root.path, 'runtimes')),
    cache: Directory(p.join(root.path, 'cache')),
  );
}

LocalInstancePaths _paths(Directory root, String id) {
  return LocalInstancePaths(
    LocalInstanceConfig(
      tag: _tag,
      sourceDir: '',
      instanceDir: p.join(root.path, 'instances', id),
      port: 20480,
      runtimeMode: LocalRuntimeMode.release,
    ),
  );
}

List<int> _zipWithEntries(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    archive.add(ArchiveFile.bytes(name, utf8.encode(content)));
  });
  return ZipEncoder().encodeBytes(archive);
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

String _releaseJson({
  String tagName = _tag,
  bool draft = false,
  required List<Map<String, dynamic>> assets,
}) {
  return jsonEncode(<String, Object?>{
    'tag_name': tagName,
    'draft': draft,
    'prerelease': true,
    'assets': assets,
  });
}

Map<String, dynamic> _assetEntry({
  required String name,
  required int size,
  String? digest,
  String? url,
}) {
  return <String, dynamic>{
    'name': name,
    'size': size,
    'digest': digest,
    'browser_download_url':
        url ??
        'https://github.com/OlivOS-Team/OlivOS/releases/download/$_tag/$name',
  };
}

MockClient _releaseClient({
  required List<Uri> requests,
  required List<int> zipBytes,
  String? digest,
  String? assetName,
  List<Map<String, dynamic>>? assets,
  String tagName = _tag,
  bool draft = false,
  bool failProxy = false,
}) {
  final name = assetName ?? 'OlivOS-Win-CLI.zip';
  final sha = digest ?? 'sha256:${_sha256Hex(zipBytes)}';
  return MockClient((request) async {
    requests.add(request.url);
    final url = request.url;
    if (failProxy && url.host == 'proxy-a.example') {
      return http.Response('bad gateway', 502);
    }
    if (url.host == 'api.github.com' &&
        url.path == '/repos/OlivOS-Team/OlivOS/releases/tags/$_tag') {
      return http.Response(
        _releaseJson(
          tagName: tagName,
          draft: draft,
          assets:
              assets ??
              [_assetEntry(name: name, size: zipBytes.length, digest: sha)],
        ),
        200,
      );
    }
    if (url.host == 'github.com' &&
        url.path == '/OlivOS-Team/OlivOS/releases/download/$_tag/$name') {
      return http.Response.bytes(zipBytes, 200);
    }
    return http.Response('not found', 404);
  });
}

void main() {
  test('按平台与架构映射到 CLI 资产名，不选择 GUI 资产', () {
    expect(
      releaseAssetCandidates(
        isWindows: true,
        isMacOS: false,
        abi: Abi.windowsX64,
        tag: _tag,
      ),
      ['OlivOS-Win-CLI.zip', 'OlivOS-Win-CLI-$_tag.zip'],
    );
    expect(
      releaseAssetCandidates(
        isWindows: true,
        isMacOS: false,
        abi: Abi.windowsArm64,
        tag: _tag,
      ),
      ['OlivOS-Win-CLI-arm64.zip', 'OlivOS-Win-CLI-arm64-$_tag.zip'],
    );
    expect(
      releaseAssetCandidates(
        isWindows: false,
        isMacOS: false,
        abi: Abi.linuxX64,
        tag: _tag,
      ),
      ['OlivOS-Linux.zip', 'OlivOS-Linux-$_tag.zip'],
    );
    expect(
      releaseAssetCandidates(
        isWindows: false,
        isMacOS: false,
        abi: Abi.linuxArm64,
        tag: _tag,
      ),
      ['OlivOS-Linux-arm64.zip', 'OlivOS-Linux-arm64-$_tag.zip'],
    );
    expect(
      releaseAssetCandidates(
        isWindows: false,
        isMacOS: true,
        abi: Abi.macosX64,
        tag: _tag,
      ),
      ['OlivOS-MacOS.zip', 'OlivOS-MacOS-$_tag.zip'],
    );
    expect(
      releaseAssetCandidates(
        isWindows: false,
        isMacOS: true,
        abi: Abi.macosArm64,
        tag: _tag,
      ),
      ['OlivOS-MacOS-arm64.zip', 'OlivOS-MacOS-arm64-$_tag.zip'],
    );
    expect(
      () => releasePlatformKey(
        isWindows: true,
        isMacOS: false,
        abi: Abi.linuxX64,
      ),
      throwsA(isA<ReleaseAssetException>()),
    );
    expect(
      () => releaseAssetCandidates(
        isWindows: false,
        isMacOS: false,
        abi: Abi.androidArm64,
        tag: _tag,
      ),
      throwsA(isA<ReleaseAssetException>()),
    );
  });

  test('resolveAsset 解析标准 CLI 资产并规范化摘要', () async {
    final requests = <Uri>[];
    const digest =
        'sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response(
        _releaseJson(
          assets: [
            _assetEntry(name: 'OlivOS-Linux.zip', size: 1234, digest: digest),
            _assetEntry(name: 'OlivOS-Win-CLI.zip', size: 99, digest: digest),
          ],
        ),
        200,
      );
    });
    final repository = ReleaseAssetRepository(
      client: client,
      isWindows: false,
      isMacOS: false,
      abi: Abi.linuxX64,
    );

    final asset = await repository.resolveAsset(tag: _tag);

    expect(requests.single.host, 'api.github.com');
    expect(asset.tag, _tag);
    expect(asset.name, 'OlivOS-Linux.zip');
    expect(asset.size, 1234);
    expect(asset.sha256Digest, 'a' * 64);
    expect(
      asset.downloadUri.toString(),
      'https://github.com/OlivOS-Team/OlivOS/releases/download/$_tag/OlivOS-Linux.zip',
    );
  });

  test('resolveAsset 在标准名缺失时回退到带 tag 后缀的副本', () async {
    final client = MockClient((request) async {
      return http.Response(
        _releaseJson(
          assets: [
            _assetEntry(
              name: 'OlivOS-Win-CLI-arm64-$_tag.zip',
              size: 2048,
              digest: 'sha256:${'b' * 64}',
            ),
          ],
        ),
        200,
      );
    });
    final repository = ReleaseAssetRepository(
      client: client,
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsArm64,
    );

    final asset = await repository.resolveAsset(tag: _tag);

    expect(asset.name, 'OlivOS-Win-CLI-arm64-$_tag.zip');
  });

  test('resolveAsset 拒绝 tag 不一致、草稿、缺少摘要与无 CLI 资产', () async {
    Future<void> expectRejected(
      Future<http.Response> Function(http.Request request) handler,
    ) async {
      final repository = ReleaseAssetRepository(
        client: MockClient(handler),
        isWindows: true,
        isMacOS: false,
        abi: Abi.windowsX64,
      );
      final asset = await repository
          .resolveAsset(
            tag: _tag,
            network: const NetworkSettings(autoFallback: false),
          )
          .then<Object?>((value) => value)
          .catchError((Object error) => error);
      expect(asset, isA<ReleaseAssetException>());
    }

    await expectRejected(
      (_) async => http.Response(
        _releaseJson(
          tagName: 'other',
          assets: [
            _assetEntry(
              name: 'OlivOS-Win-CLI.zip',
              size: 1,
              digest: 'sha256:${'c' * 64}',
            ),
          ],
        ),
        200,
      ),
    );
    await expectRejected(
      (_) async => http.Response(
        _releaseJson(
          draft: true,
          assets: [
            _assetEntry(
              name: 'OlivOS-Win-CLI.zip',
              size: 1,
              digest: 'sha256:${'c' * 64}',
            ),
          ],
        ),
        200,
      ),
    );
    await expectRejected(
      (_) async => http.Response(
        _releaseJson(
          assets: [_assetEntry(name: 'OlivOS-Win-CLI.zip', size: 1)],
        ),
        200,
      ),
    );
    await expectRejected(
      (_) async => http.Response(
        _releaseJson(
          assets: [
            _assetEntry(
              name: 'OlivOS-Win.zip',
              size: 1,
              digest: 'sha256:${'c' * 64}',
            ),
          ],
        ),
        200,
      ),
    );
    await expectRejected((_) async => http.Response('not found', 404));
  });

  test('ensureExecutable 下载、校验、解压并复用实例缓存', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final zipBytes = _zipWithEntries({'OlivOS.exe': 'fake-cli-binary'});
    final requests = <Uri>[];
    final repository = ReleaseAssetRepository(
      client: _releaseClient(requests: requests, zipBytes: zipBytes),
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
    );
    final directories = _directories(temp);
    final paths = _paths(temp, 'release-1');
    final progress = <LocalDeploymentProgress>[];
    final tracker = LocalDeploymentProgressTracker(
      steps: const [
        LocalDeploymentStep.downloadRelease,
        LocalDeploymentStep.startInstance,
      ],
      onProgress: progress.add,
    );

    final info = await repository.ensureExecutable(
      tag: _tag,
      paths: paths,
      directories: directories,
      network: const NetworkSettings(autoFallback: false),
      progress: tracker,
    );

    final executable = File(paths.releaseExecutablePath(isWindows: true));
    expect(await executable.exists(), isTrue);
    expect(await executable.readAsBytes(), utf8.encode('fake-cli-binary'));
    expect(info.tag, _tag);
    expect(info.assetName, 'OlivOS-Win-CLI.zip');
    expect(info.sha256Digest, _sha256Hex(zipBytes));
    expect(info.size, zipBytes.length);
    expect(info.routeId, 'direct');
    expect(info.executablePath, executable.path);

    final metadata = jsonDecode(
      await File(paths.releaseMetadataPath).readAsString(),
    );
    expect(metadata['tag'], _tag);
    expect(metadata['executableName'], 'OlivOS.exe');
    expect(metadata['assetName'], 'OlivOS-Win-CLI.zip');
    expect(metadata['sha256'], _sha256Hex(zipBytes));
    expect(metadata['platform'], 'windows-x64');

    final cachedArchive = File(
      p.join(
        directories.cache.path,
        'releases',
        _tag,
        'windows-x64',
        'OlivOS-Win-CLI.zip',
      ),
    );
    expect(await cachedArchive.exists(), isTrue);
    expect(await cachedArchive.readAsBytes(), zipBytes);
    expect(
      progress.last.steps
          .firstWhere(
            (step) => step.step == LocalDeploymentStep.downloadRelease,
          )
          .status,
      LocalDeploymentStepStatus.done,
    );

    final requestCount = requests.length;
    final cachedProgress = <LocalDeploymentProgress>[];
    await repository.ensureExecutable(
      tag: _tag,
      paths: paths,
      directories: directories,
      network: const NetworkSettings(autoFallback: false),
      progress: LocalDeploymentProgressTracker(
        steps: const [LocalDeploymentStep.downloadRelease],
        onProgress: cachedProgress.add,
      ),
    );
    expect(requests.length, requestCount);
    expect(cachedProgress, isNotEmpty);
    expect(cachedProgress.last.isComplete, isTrue);

    final secondPaths = _paths(temp, 'release-2');
    await repository.ensureExecutable(
      tag: _tag,
      paths: secondPaths,
      directories: directories,
      network: const NetworkSettings(autoFallback: false),
    );
    expect(requests.length, requestCount + 1);
    expect(requests.where((uri) => uri.host == 'github.com'), hasLength(1));
    expect(
      await File(secondPaths.releaseExecutablePath(isWindows: true))
          .readAsString(),
      'fake-cli-binary',
    );
    await executable.writeAsString('mutated');
    expect(
      await File(secondPaths.releaseExecutablePath(isWindows: true))
          .readAsString(),
      'fake-cli-binary',
    );
  });

  test('ensureExecutable 在代理站失败后回退直连并记录路由', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final zipBytes = _zipWithEntries({'OlivOS.exe': 'fake-cli-binary'});
    final requests = <Uri>[];
    final repository = ReleaseAssetRepository(
      client: _releaseClient(
        requests: requests,
        zipBytes: zipBytes,
        failProxy: true,
      ),
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
    );
    const network = NetworkSettings(
      downloadSourceId: 'proxy-a',
      proxyStations: [
        ProxyStation(
          id: 'proxy-a',
          name: 'Proxy A',
          type: ProxyStationType.prefix,
          url: 'https://proxy-a.example/',
        ),
      ],
    );

    final info = await repository.ensureExecutable(
      tag: _tag,
      paths: _paths(temp, 'release-1'),
      directories: _directories(temp),
      network: network,
    );

    expect(info.routeId, 'direct');
    expect(requests.any((uri) => uri.host == 'proxy-a.example'), isTrue);
    expect(requests.any((uri) => uri.host == 'github.com'), isTrue);
  });

  test('ensureExecutable 摘要或大小不一致时失败且不落地文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final zipBytes = _zipWithEntries({'OlivOS.exe': 'fake-cli-binary'});
    final requests = <Uri>[];
    final repository = ReleaseAssetRepository(
      client: _releaseClient(
        requests: requests,
        zipBytes: zipBytes,
        digest: 'sha256:${'0' * 64}',
      ),
      isWindows: true,
      isMacOS: false,
      abi: Abi.windowsX64,
    );
    final paths = _paths(temp, 'release-1');
    final failedProgress = <LocalDeploymentProgress>[];
    final tracker = LocalDeploymentProgressTracker(
      steps: const [LocalDeploymentStep.downloadRelease],
      onProgress: failedProgress.add,
    );

    ReleaseAssetException? caught;
    try {
      await repository.ensureExecutable(
        tag: _tag,
        paths: paths,
        directories: _directories(temp),
        network: const NetworkSettings(autoFallback: false),
        progress: tracker,
      );
    } on ReleaseAssetException catch (error) {
      caught = error;
    }

    expect(caught, isNotNull);
    expect(caught!.attempts.join('\n'), contains('SHA-256 digest mismatch'));
    expect(
      await File(paths.releaseExecutablePath(isWindows: true)).exists(),
      isFalse,
    );
    expect(await File(paths.releaseMetadataPath).exists(), isFalse);
    final cacheDir = Directory(
      p.join(_directories(temp).cache.path, 'releases', _tag, 'windows-x64'),
    );
    expect(
      await cacheDir.exists() &&
          cacheDir.listSync().any(
            (entry) => p.basename(entry.path).endsWith('.zip'),
          ),
      isFalse,
    );
    expect(
      failedProgress.last.steps.single.status,
      LocalDeploymentStepStatus.failed,
    );
  });

  test('ensureExecutable 拒绝包含多余条目或非预期名称的压缩包', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-release-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final multiEntry = _zipWithEntries({
      'OlivOS.exe': 'fake-cli-binary',
      'extra.txt': 'unexpected',
    });
    final wrongName = _zipWithEntries({'other.exe': 'fake-cli-binary'});
    for (final zipBytes in [multiEntry, wrongName]) {
      final repository = ReleaseAssetRepository(
        client: _releaseClient(requests: [], zipBytes: zipBytes),
        isWindows: true,
        isMacOS: false,
        abi: Abi.windowsX64,
      );
      final paths = _paths(temp, 'release-${zipBytes.length}');
      await expectLater(
        repository.ensureExecutable(
          tag: _tag,
          paths: paths,
          directories: _directories(temp),
          network: const NetworkSettings(autoFallback: false),
        ),
        throwsA(isA<ReleaseAssetException>()),
      );
      expect(
        await File(paths.releaseExecutablePath(isWindows: true)).exists(),
        isFalse,
      );
    }
  });
}
