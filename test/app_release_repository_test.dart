import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/core/app_update_target.dart';
import 'package:olivos_companion/core/semantic_version.dart';
import 'package:olivos_companion/data/app_release_repository.dart';
import 'package:olivos_companion/models/app_update_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

Map<String, dynamic> _asset({
  required String name,
  required int size,
  String? digest,
}) {
  return <String, dynamic>{
    'name': name,
    'size': size,
    'digest': digest,
    'browser_download_url':
        'https://github.com/OlivOS-Team/OlivOS-Companion/releases/download/v1.0.0/$name',
  };
}

Map<String, dynamic> _release({
  required String tag,
  required bool prerelease,
  List<Map<String, dynamic>> assets = const [],
  bool draft = false,
  String body = 'notes',
}) {
  return <String, dynamic>{
    'tag_name': tag,
    'prerelease': prerelease,
    'draft': draft,
    'name': 'Release $tag',
    'body': body,
    'html_url':
        'https://github.com/OlivOS-Team/OlivOS-Companion/releases/tag/$tag',
    'published_at': '2026-12-21T00:00:00Z',
    'assets': assets,
  };
}

MockClient _releasesClient({
  required List<Map<String, dynamic>> releases,
  Map<String, List<int>> downloads = const {},
  Map<String, List<int>> sidecars = const {},
  List<Uri>? requests,
  bool failProxy = false,
}) {
  return MockClient((request) async {
    requests?.add(request.url);
    final url = request.url;
    if (failProxy && url.host == 'proxy-a.example') {
      return http.Response('bad gateway', 502);
    }
    if (url.host == 'api.github.com' &&
        url.path == '/repos/OlivOS-Team/OlivOS-Companion/releases') {
      return http.Response(jsonEncode(releases), 200);
    }
    final name = url.pathSegments.isEmpty ? '' : url.pathSegments.last;
    if (url.host == 'github.com' && url.path.contains('/releases/download/')) {
      final bytes = downloads[name];
      if (bytes != null) return http.Response.bytes(bytes, 200);
      final sidecar = sidecars[name];
      if (sidecar != null) return http.Response.bytes(sidecar, 200);
    }
    return http.Response('not found', 404);
  });
}

void main() {
  test('SemanticVersion 解析并正确比较版本与预发布', () {
    expect(
      SemanticVersion.tryParse('v0.9.0')!
          .compareTo(SemanticVersion.tryParse('0.10.0-beta.1')!),
      lessThan(0),
    );
    expect(
      SemanticVersion.tryParse('0.10.0-beta.1')!
          .compareTo(SemanticVersion.tryParse('0.10.0-beta.2')!),
      lessThan(0),
    );
    expect(
      SemanticVersion.tryParse('0.10.0-beta.2')!
          .compareTo(SemanticVersion.tryParse('0.10.0')!),
      lessThan(0),
    );
    expect(
      SemanticVersion.tryParse('0.10.0+build.5')!
          .compareTo(SemanticVersion.tryParse('0.10.0')!),
      0,
    );
    expect(SemanticVersion.tryParse('v0.9')!.patch, 0);
    expect(SemanticVersion.tryParse('bad'), isNull);
    expect(SemanticVersion.tryParse('1.2.3-'), isNull);
  });

  test('平台/安装形态识别', () {
    expect(
      resolveAppUpdateTarget(
        isWindows: true,
        isMacOS: false,
        isLinux: false,
        isAndroid: false,
        isIOS: false,
        isPortable: true,
        isRemoteBuild: false,
        abi: Abi.windowsX64,
      ).type,
      AppUpdateTargetType.windowsPortable,
    );
    expect(
      resolveAppUpdateTarget(
        isWindows: true,
        isMacOS: false,
        isLinux: false,
        isAndroid: false,
        isIOS: false,
        isPortable: false,
        isRemoteBuild: false,
        abi: Abi.windowsX64,
      ).type,
      AppUpdateTargetType.windowsInstaller,
    );
    expect(
      resolveAppUpdateTarget(
        isWindows: false,
        isMacOS: false,
        isLinux: false,
        isAndroid: true,
        isIOS: false,
        isPortable: false,
        isRemoteBuild: true,
        abi: Abi.androidArm64,
      ).type,
      AppUpdateTargetType.androidRemote,
    );
    expect(
      resolveAppUpdateTarget(
        isWindows: false,
        isMacOS: false,
        isLinux: false,
        isAndroid: true,
        isIOS: false,
        isPortable: false,
        isRemoteBuild: false,
        abi: Abi.androidArm64,
      ).type,
      AppUpdateTargetType.androidFull,
    );
    expect(
      resolveAppUpdateTarget(
        isWindows: false,
        isMacOS: true,
        isLinux: false,
        isAndroid: false,
        isIOS: false,
        isPortable: false,
        isRemoteBuild: false,
        abi: Abi.macosArm64,
      ).type,
      AppUpdateTargetType.macos,
    );
    expect(
      resolveAppUpdateTarget(
        isWindows: false,
        isMacOS: false,
        isLinux: false,
        isAndroid: false,
        isIOS: true,
        isPortable: false,
        isRemoteBuild: false,
        abi: Abi.iosArm64,
      ).type,
      AppUpdateTargetType.ios,
    );
  });

  test('按渠道选择最新 Release，排除草稿与预发布（正式版渠道）', () async {
    final releases = [
      _release(
        tag: 'v0.11.0',
        prerelease: false,
        draft: true,
        assets: [
          _asset(
            name: 'olivos-companion-0.11.0-windows-setup-x64.exe',
            size: 10,
            digest: 'sha256:${'a' * 64}',
          ),
        ],
      ),
      _release(
        tag: 'v0.10.0-beta.1',
        prerelease: true,
        body: 'beta notes',
        assets: [
          _asset(
            name: 'olivos-companion-0.10.0-beta.1-windows-setup-x64.exe',
            size: 20,
            digest: 'sha256:${'B' * 64}',
          ),
        ],
      ),
      _release(
        tag: 'v0.9.1',
        prerelease: false,
        body: 'stable notes',
        assets: [
          _asset(
            name: 'olivos-companion-0.9.1-windows-setup-x64.exe',
            size: 30,
            digest: 'sha256:${'c' * 64}',
          ),
        ],
      ),
      _release(
        tag: 'v0.9.0',
        prerelease: false,
        assets: [
          _asset(
            name: 'olivos-companion-0.9.0-windows-setup-x64.exe',
            size: 40,
          ),
        ],
      ),
    ];
    final requests = <Uri>[];
    final repository = AppReleaseRepository(
      client: _releasesClient(releases: releases, requests: requests),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.windowsInstaller,
        abi: Abi.windowsX64,
      ),
    );

    final stable = await repository.fetchLatestRelease(
      channel: AppUpdateChannel.stable,
    );
    expect(stable?.tagName, 'v0.9.1');
    expect(stable?.version, '0.9.1');
    expect(stable?.body, 'stable notes');
    expect(stable?.prerelease, isFalse);
    expect(
      stable?.htmlUrl.toString(),
      'https://github.com/OlivOS-Team/OlivOS-Companion/releases/tag/v0.9.1',
    );
    expect(stable?.assets.single.sha256Digest, 'c' * 64);

    final beta = await repository.fetchLatestRelease(
      channel: AppUpdateChannel.beta,
    );
    expect(beta?.tagName, 'v0.10.0-beta.1');
    expect(beta?.version, '0.10.0-beta.1');
    expect(beta?.prerelease, isTrue);
    expect(beta?.assets.single.sha256Digest, 'b' * 64);
    expect(requests.every((uri) => uri.host == 'api.github.com'), isTrue);
  });

  test('正式版渠道没有正式发布时返回 null，API 路由失败回退并报错', () async {
    final repository = AppReleaseRepository(
      client: _releasesClient(
        releases: [_release(tag: 'v0.10.0-beta.1', prerelease: true)],
      ),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.windowsInstaller,
        abi: Abi.windowsX64,
      ),
    );
    expect(
      await repository.fetchLatestRelease(channel: AppUpdateChannel.stable),
      isNull,
    );

    final fallbackRequests = <Uri>[];
    final proxyRepository = AppReleaseRepository(
      client: _releasesClient(
        releases: [_release(tag: 'v1.0.0', prerelease: false)],
        requests: fallbackRequests,
        failProxy: true,
      ),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.windowsInstaller,
        abi: Abi.windowsX64,
      ),
    );
    final release = await proxyRepository.fetchLatestRelease(
      channel: AppUpdateChannel.stable,
      network: const NetworkSettings(
        downloadSourceId: 'proxy-a',
        proxyStations: [
          ProxyStation(
            id: 'proxy-a',
            name: 'Proxy A',
            type: ProxyStationType.prefix,
            url: 'https://proxy-a.example/',
          ),
        ],
      ),
    );
    expect(release?.version, '1.0.0');
    expect(
      fallbackRequests.any((uri) => uri.host == 'proxy-a.example'),
      isTrue,
    );
    expect(fallbackRequests.any((uri) => uri.host == 'api.github.com'), isTrue);

    final failing = AppReleaseRepository(
      client: MockClient((_) async => http.Response('error', 500)),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.windowsInstaller,
        abi: Abi.windowsX64,
      ),
    );
    await expectLater(
      failing.fetchLatestRelease(
        channel: AppUpdateChannel.stable,
        network: const NetworkSettings(autoFallback: false),
      ),
      throwsA(isA<AppUpdateException>()),
    );
  });

  test('按平台与包身份严格匹配资产：Windows 安装包与 Android 双版本不混用', () {
    final release = AppReleaseInfo(
      tagName: 'v1.2.3',
      version: '1.2.3',
      name: 'Release',
      body: '',
      htmlUrl: Uri.parse(
        'https://github.com/OlivOS-Team/OlivOS-Companion/releases/tag/v1.2.3',
      ),
      publishedAt: null,
      prerelease: false,
      semanticVersion: SemanticVersion.tryParse('1.2.3')!,
      assets: [
        AppReleaseAsset(
          name: 'olivos-companion-1.2.3-windows-setup-x64.exe',
          size: 10,
          sha256Digest: null,
          downloadUri: Uri.parse('https://github.com/a/setup.exe'),
        ),
        AppReleaseAsset(
          name: 'olivos-companion-1.2.3-android-arm64-v8a.apk',
          size: 10,
          sha256Digest: null,
          downloadUri: Uri.parse('https://github.com/a/full-arm64.apk'),
        ),
        AppReleaseAsset(
          name: 'olivos-companion-1.2.3-android-universal.apk',
          size: 10,
          sha256Digest: null,
          downloadUri: Uri.parse('https://github.com/a/full-universal.apk'),
        ),
        AppReleaseAsset(
          name: 'olivos-companion-remote-1.2.3-android-universal.apk',
          size: 10,
          sha256Digest: null,
          downloadUri: Uri.parse('https://github.com/a/remote-universal.apk'),
        ),
      ],
    );

    AppReleaseRepository repoFor(AppUpdateTarget target) =>
        AppReleaseRepository(
          client: MockClient((_) async => http.Response('', 404)),
          target: target,
        );

    expect(
      repoFor(
        const AppUpdateTarget(
          type: AppUpdateTargetType.windowsInstaller,
          abi: Abi.windowsX64,
        ),
      ).matchTargetAsset(release)?.name,
      'olivos-companion-1.2.3-windows-setup-x64.exe',
    );
    expect(
      repoFor(
        const AppUpdateTarget(
          type: AppUpdateTargetType.windowsPortable,
          abi: Abi.windowsX64,
        ),
      ).matchTargetAsset(release),
      isNull,
    );
    expect(
      repoFor(
        const AppUpdateTarget(
          type: AppUpdateTargetType.androidFull,
          abi: Abi.androidArm64,
        ),
      ).matchTargetAsset(release)?.name,
      'olivos-companion-1.2.3-android-arm64-v8a.apk',
    );
    expect(
      repoFor(
        const AppUpdateTarget(
          type: AppUpdateTargetType.androidFull,
          abi: Abi.androidX64,
        ),
      ).matchTargetAsset(release)?.name,
      'olivos-companion-1.2.3-android-universal.apk',
    );
    expect(
      repoFor(
        const AppUpdateTarget(
          type: AppUpdateTargetType.androidRemote,
          abi: Abi.androidArm64,
        ),
      ).matchTargetAsset(release)?.name,
      'olivos-companion-remote-1.2.3-android-universal.apk',
    );
  });

  test('Android 远程版不会回退下载完整版资产', () {
    final release = AppReleaseInfo(
      tagName: 'v1.2.3',
      version: '1.2.3',
      name: 'Release',
      body: '',
      htmlUrl: Uri.parse('https://example.com'),
      publishedAt: null,
      prerelease: false,
      semanticVersion: SemanticVersion.tryParse('1.2.3')!,
      assets: [
        AppReleaseAsset(
          name: 'olivos-companion-1.2.3-android-universal.apk',
          size: 10,
          sha256Digest: null,
          downloadUri: Uri.parse('https://example.com/full.apk'),
        ),
      ],
    );
    final repository = AppReleaseRepository(
      client: MockClient((_) async => http.Response('', 404)),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.androidRemote,
        abi: Abi.androidArm64,
      ),
    );
    expect(repository.matchTargetAsset(release), isNull);
  });

  test('下载资产流式写入、校验摘要与大小并报告进度，失败时清理临时文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-app-update-');
    addTearDown(() => temp.delete(recursive: true));
    final bytes = utf8.encode('installer-binary-data');
    final digest = _sha256Hex(bytes);
    final assets = [
      _asset(
        name: 'olivos-companion-1.2.3-windows-setup-x64.exe',
        size: bytes.length,
        digest: 'sha256:$digest',
      ),
    ];
    final release = _release(tag: 'v1.2.3', prerelease: false, assets: assets);
    final requests = <Uri>[];
    final repository = AppReleaseRepository(
      client: _releasesClient(
        releases: [release],
        downloads: {'olivos-companion-1.2.3-windows-setup-x64.exe': bytes},
        requests: requests,
      ),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.windowsInstaller,
        abi: Abi.windowsX64,
      ),
    );
    final parsed = await repository.fetchLatestRelease(
      channel: AppUpdateChannel.stable,
    );
    final asset = repository.matchTargetAsset(parsed!)!;
    final progress = <(int, int?, double?)>[];
    final result = await repository.downloadAsset(
      release: parsed,
      asset: asset,
      destinationDirectory: temp.path,
      network: const NetworkSettings(autoFallback: false),
      onProgress: (received, total, speed) =>
          progress.add((received, total, speed)),
    );
    expect(await File(result.path).readAsBytes(), bytes);
    expect(result.sha256Digest, digest);
    expect(result.size, bytes.length);
    expect(progress, isNotEmpty);
    expect(progress.last.$1, bytes.length);
    expect(progress.last.$2, bytes.length);
    expect(
      temp.listSync().where(
        (entity) => p.basename(entity.path).contains('.tmp'),
      ),
      isEmpty,
    );

    // 摘要不一致：失败且不留下文件/临时文件
    final badBytes = List<int>.from(bytes);
    badBytes[0] ^= 0xff;
    final badRepository = AppReleaseRepository(
      client: _releasesClient(
        releases: [release],
        downloads: {'olivos-companion-1.2.3-windows-setup-x64.exe': badBytes},
      ),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.windowsInstaller,
        abi: Abi.windowsX64,
      ),
    );
    final badDir = p.join(temp.path, 'bad');
    await expectLater(
      badRepository.downloadAsset(
        release: parsed,
        asset: asset,
        destinationDirectory: badDir,
        network: const NetworkSettings(autoFallback: false),
      ),
      throwsA(
        isA<AppUpdateException>().having(
          (error) => error.message,
          'message',
          contains('SHA-256'),
        ),
      ),
    );
    expect(
      Directory(badDir).existsSync()
          ? Directory(badDir)
                .listSync()
                .where((e) => e.path.contains('setup-x64.exe'))
                .toList()
          : const [],
      isEmpty,
    );
  });

  test('资产缺少 digest 时使用同名 .sha256 文件校验，并支持代理站回退', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-app-update-');
    addTearDown(() => temp.delete(recursive: true));
    final bytes = utf8.encode('android-apk-bytes');
    final digest = _sha256Hex(bytes);
    const name = 'olivos-companion-remote-1.2.3-android-arm64-v8a.apk';
    final assets = [
      _asset(name: name, size: bytes.length),
      _asset(name: '$name.sha256', size: 100, digest: 'sha256:${'d' * 64}'),
    ];
    final release = _release(tag: 'v1.2.3', prerelease: false, assets: assets);
    final requests = <Uri>[];
    final streamedRequests = <Uri>[];
    final client = MockClient((request) async {
      final url = request.url;
      requests.add(url);
      if (url.host == 'api.github.com' &&
          url.path == '/repos/OlivOS-Team/OlivOS-Companion/releases') {
        return http.Response(jsonEncode([release]), 200);
      }
      if (url.host == 'proxy-a.example') {
        return http.Response('bad gateway', 502);
      }
      if (url.host == 'github.com') {
        streamedRequests.add(url);
        final last = url.pathSegments.last;
        if (last == name) return http.Response.bytes(bytes, 200);
        if (last == '$name.sha256') {
          return http.Response('$digest  $name\n', 200);
        }
      }
      return http.Response('not found', 404);
    });
    final repository = AppReleaseRepository(
      client: client,
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.androidRemote,
        abi: Abi.androidArm64,
      ),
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
    final parsed = await repository.fetchLatestRelease(
      channel: AppUpdateChannel.stable,
      network: network,
    );
    final asset = repository.matchTargetAsset(parsed!)!;
    expect(asset.name, name);
    final result = await repository.downloadAsset(
      release: parsed,
      asset: asset,
      destinationDirectory: temp.path,
      network: network,
    );
    expect(await File(result.path).readAsBytes(), bytes);
    expect(result.sha256Digest, digest);
    expect(requests.any((uri) => uri.host == 'proxy-a.example'), isTrue);
    expect(
      streamedRequests.any((uri) => uri.path.endsWith('$name.sha256')),
      isTrue,
    );
    expect(streamedRequests.any((uri) => uri.path.endsWith(name)), isTrue);
  });

  test('资产与校验文件都缺失时返回明确错误', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-app-update-');
    addTearDown(() => temp.delete(recursive: true));
    final bytes = utf8.encode('data');
    const name = 'olivos-companion-1.2.3-android-universal.apk';
    final release = _release(
      tag: 'v1.2.3',
      prerelease: false,
      assets: [_asset(name: name, size: bytes.length)],
    );
    final repository = AppReleaseRepository(
      client: _releasesClient(releases: [release], downloads: {name: bytes}),
      target: const AppUpdateTarget(
        type: AppUpdateTargetType.androidFull,
        abi: Abi.androidArm64,
      ),
    );
    final parsed = await repository.fetchLatestRelease(
      channel: AppUpdateChannel.stable,
      network: const NetworkSettings(autoFallback: false),
    );
    final asset = repository.matchTargetAsset(parsed!)!;
    await expectLater(
      repository.downloadAsset(
        release: parsed,
        asset: asset,
        destinationDirectory: temp.path,
        network: const NetworkSettings(autoFallback: false),
      ),
      throwsA(
        isA<AppUpdateException>().having(
          (error) => error.message,
          'message',
          contains('SHA-256'),
        ),
      ),
    );
  });
}
