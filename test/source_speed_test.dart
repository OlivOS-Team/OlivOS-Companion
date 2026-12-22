import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/data/source_speed_test.dart';
import 'package:olivos_companion/models/network_settings.dart';

const _defaultTarget =
    'https://raw.githubusercontent.com/OlivOS-Team/OlivOS-Companion/main/resource/speedtest.txt';

List<int> _payload([int size = 2048]) =>
    List<int>.generate(size, (i) => i % 251);

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

String? _header(Map<String, String> headers, String name) {
  final lower = name.toLowerCase();
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == lower) return entry.value;
  }
  return null;
}

void main() {
  test('测速覆盖直连与启用的代理站，并跳过禁用站点', () async {
    final payload = _payload(speedTestFileBytes);
    final requested = <String>[];
    final headers = <Map<String, String>>[];
    final tester = SourceSpeedTester(
      expectedSha256: _sha(payload),
      clientProvider: (settings) async => MockClient((request) async {
        requested.add(request.url.toString());
        headers.add(Map<String, String>.from(request.headers));
        return http.Response.bytes(payload, 200);
      }),
    );
    final network = NetworkSettings(
      proxyStations: const [
        ProxyStation(
          id: 'a',
          name: 'Station A',
          type: ProxyStationType.prefix,
          url: 'https://a.example/',
        ),
        ProxyStation(
          id: 'b',
          name: 'Station B',
          type: ProxyStationType.prefix,
          url: 'https://b.example/',
          enabled: false,
        ),
        ProxyStation(
          id: 'c',
          name: 'Station C',
          type: ProxyStationType.template,
          url: 'https://c.example/raw/{owner}/{repo}?url={url}',
        ),
      ],
    );

    final results = await tester.testAll(network);

    expect(results.map((r) => r.sourceId), ['direct', 'a', 'c']);
    expect(results.every((r) => r.success), isTrue);
    expect(results.every((r) => r.bytes == speedTestFileBytes), isTrue);
    expect(results.every((r) => (r.bytesPerSecond ?? 0) > 0), isTrue);
    expect(requested, [
      _defaultTarget,
      'https://a.example/$_defaultTarget',
      'https://c.example/raw/OlivOS-Team/OlivOS-Companion?url=$_defaultTarget',
    ]);
    expect(
      headers.every(
        (h) =>
            _header(h, 'Accept-Encoding') == 'identity' &&
            _header(h, 'User-Agent') == 'OlivOS-Companion' &&
            _header(h, 'Accept') == null,
      ),
      isTrue,
    );
  });

  test('单个站点失败不影响其它路线并记录错误', () async {
    final payload = _payload();
    final tester = SourceSpeedTester(
      expectedSha256: _sha(payload),
      clientProvider: (settings) async => MockClient((request) async {
        if (request.url.host == 'a.example') {
          return http.Response('bad gateway', 502);
        }
        return http.Response.bytes(payload, 200);
      }),
    );
    final network = NetworkSettings(
      proxyStations: const [
        ProxyStation(
          id: 'a',
          name: 'Station A',
          type: ProxyStationType.prefix,
          url: 'https://a.example/',
        ),
      ],
    );

    final results = await tester.testAll(network);

    expect(results[0].success, isTrue);
    expect(results[0].bytes, payload.length);
    expect(results[1].success, isFalse);
    expect(results[1].error, 'HTTP 502');
  });

  test('不适用于目标域名的代理站返回不可用且不发请求', () async {
    final payload = _payload();
    final requested = <Uri>[];
    final tester = SourceSpeedTester(
      expectedSha256: _sha(payload),
      clientProvider: (settings) async => MockClient((request) async {
        requested.add(request.url);
        return http.Response.bytes(payload, 200);
      }),
    );
    final network = NetworkSettings(
      proxyStations: const [
        ProxyStation(
          id: 'only-github',
          name: 'Only GitHub',
          type: ProxyStationType.prefix,
          url: 'https://x.example/',
          appliesToHosts: ['github.com'],
        ),
      ],
    );

    final results = await tester.testAll(network);

    expect(results.last.success, isFalse);
    expect(results.last.error, isNotNull);
    expect(requested.map((uri) => uri.host).toSet(), {
      'raw.githubusercontent.com',
    });
  });

  test('SHA-256 不匹配时返回失败', () async {
    final payload = _payload();
    final corrupted = List<int>.from(payload)..[0] ^= 0xff;
    final tester = SourceSpeedTester(
      expectedSha256: _sha(payload),
      clientProvider: (settings) async =>
          MockClient((request) async => http.Response.bytes(corrupted, 200)),
    );

    final results = await tester.testAll(
      const NetworkSettings(proxyStations: []),
    );

    expect(results.single.success, isFalse);
    expect(results.single.error, contains('SHA-256 mismatch'));
  });

  test('响应超过 maxBytes 时取消读取并返回失败', () async {
    var cancelled = false;
    late StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: () {
        controller.add(List<int>.filled(64, 1));
      },
      onCancel: () {
        cancelled = true;
      },
    );
    final tester = SourceSpeedTester(
      target: Uri.parse('https://example.test/speedtest.txt'),
      maxBytes: 32,
      expectedSha256: _sha(const []),
      clientProvider: (settings) async => MockClient.streaming(
        (request, bodyStream) async =>
            http.StreamedResponse(controller.stream, 200),
      ),
    );

    final results = await tester.testAll(
      const NetworkSettings(proxyStations: []),
    );

    expect(results.single.success, isFalse);
    expect(results.single.error, contains('Response size exceeded'));
    expect(cancelled, isTrue);
    await controller.close();
  });

  test('读取超时返回失败', () async {
    final controller = StreamController<List<int>>();
    final tester = SourceSpeedTester(
      target: Uri.parse('https://example.test/speedtest.txt'),
      timeout: const Duration(milliseconds: 20),
      expectedSha256: _sha(const []),
      clientProvider: (settings) async => MockClient.streaming(
        (request, bodyStream) async =>
            http.StreamedResponse(controller.stream, 200),
      ),
    );

    final results = await tester.testAll(
      const NetworkSettings(proxyStations: []),
    );

    expect(results.single.success, isFalse);
    expect(results.single.error, contains('TimeoutException'));
    await controller.close();
  });

  test('仓库测速文件大小与 SHA-256 与源码常量一致', () async {
    final bytes = await File('resource/speedtest.txt').readAsBytes();
    expect(bytes.length, speedTestFileBytes);
    expect(sha256.convert(bytes).toString(), speedTestFileSha256);
  });
}
