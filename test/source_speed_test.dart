import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/data/source_speed_test.dart';
import 'package:olivos_companion/models/network_settings.dart';

void main() {
  test('测速覆盖直连与启用的代理站，并跳过禁用站点', () async {
    final requested = <String>[];
    final tester = SourceSpeedTester(
      target: Uri.parse('https://api.github.com/repos/OlivOS-Team/OlivOS'),
      clientProvider: (settings) async => MockClient((request) async {
        requested.add(request.url.toString());
        return http.Response('x' * 2048, 200);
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
          url: 'https://c.example/raw?url={url}',
        ),
      ],
    );

    final results = await tester.testAll(network);

    expect(results.map((r) => r.sourceId), ['direct', 'a', 'c']);
    expect(results.every((r) => r.success), isTrue);
    expect(results.every((r) => r.bytes == 2048), isTrue);
    expect(results.every((r) => (r.bytesPerSecond ?? 0) > 0), isTrue);
    expect(requested, [
      'https://api.github.com/repos/OlivOS-Team/OlivOS',
      'https://a.example/https://api.github.com/repos/OlivOS-Team/OlivOS',
      'https://c.example/raw?url=https://api.github.com/repos/OlivOS-Team/OlivOS',
    ]);
  });

  test('单个站点失败不影响其它路线并记录错误', () async {
    final tester = SourceSpeedTester(
      target: Uri.parse('https://api.github.com/repos/OlivOS-Team/OlivOS'),
      clientProvider: (settings) async => MockClient((request) async {
        if (request.url.host == 'a.example') {
          return http.Response('bad gateway', 502);
        }
        return http.Response('{}', 200);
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
    expect(results[1].success, isFalse);
    expect(results[1].error, 'HTTP 502');
  });

  test('不适用于目标域名的代理站返回不可用且不发请求', () async {
    final requested = <Uri>[];
    final tester = SourceSpeedTester(
      target: Uri.parse('https://api.github.com/repos/OlivOS-Team/OlivOS'),
      clientProvider: (settings) async => MockClient((request) async {
        requested.add(request.url);
        return http.Response('{}', 200);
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
    expect(requested.map((uri) => uri.host).toSet(), {'api.github.com'});
  });
}
