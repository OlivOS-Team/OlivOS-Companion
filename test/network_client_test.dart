import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/network_client.dart';
import 'package:olivos_companion/models/network_settings.dart';

void main() {
  test('解析手动代理 URL 与认证信息', () {
    final endpoint = ProxyEndpoint.parse('http://user:p%40ss@127.0.0.1:7890');
    expect(endpoint, isNotNull);
    expect(endpoint!.host, '127.0.0.1');
    expect(endpoint.port, 7890);
    expect(endpoint.username, 'user');
    expect(endpoint.password, 'p@ss');

    expect(ProxyEndpoint.parse('127.0.0.1:7890')?.port, 7890);
    expect(ProxyEndpoint.parse('https://proxy.example'), isNotNull);
    expect(ProxyEndpoint.parse('https://proxy.example')!.port, 443);
    expect(ProxyEndpoint.parse('socks5://127.0.0.1:1080'), isNull);
    expect(ProxyEndpoint.parse(''), isNull);
  });

  test('解析 Windows ProxyServer 值与 macOS scutil 输出', () {
    expect(parseWindowsProxyServer('127.0.0.1:7890')?.port, 7890);
    final perProtocol = parseWindowsProxyServer(
      'http=10.0.0.1:8080;https=10.0.0.2:8443',
    );
    expect(perProtocol?.host, '10.0.0.2');
    expect(perProtocol?.port, 8443);

    final scutil = parseScutilProxyOutput('''
<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 1
  HTTPSProxy : proxy.local
  HTTPSPort : 3128
}
''');
    expect(scutil?.host, 'proxy.local');
    expect(scutil?.port, 3128);
    expect(parseScutilProxyOutput('HTTPEnable : 0'), isNull);
  });

  test('代理指令遵守绕过列表', () {
    const endpoint = ProxyEndpoint(host: '127.0.0.1', port: 7890);
    expect(
      proxyDirectiveFor(
        endpoint,
        host: 'github.com',
        bypassList: 'localhost,127.0.0.1,::1',
      ),
      'PROXY 127.0.0.1:7890',
    );
    expect(
      proxyDirectiveFor(
        endpoint,
        host: '127.0.0.1',
        bypassList: 'localhost,127.0.0.1,::1',
      ),
      'DIRECT',
    );
    expect(
      proxyDirectiveFor(
        endpoint,
        host: 'api.github.com',
        bypassList: '.github.com',
      ),
      'DIRECT',
    );
    expect(
      proxyDirectiveFor(null, host: 'github.com', bypassList: ''),
      'DIRECT',
    );
  });

  test('SystemProxyResolver 优先环境变量，其次 Windows 注册表', () async {
    final fromEnv = SystemProxyResolver(
      environment: const {'HTTPS_PROXY': 'http://env.proxy:8080'},
      isWindows: true,
      commandRunner: (_, _) async => ProcessResult(0, 1, '', ''),
    );
    expect((await fromEnv.resolve())?.host, 'env.proxy');

    final fromRegistry = SystemProxyResolver(
      environment: const {},
      isWindows: true,
      isMacOS: false,
      commandRunner: (executable, arguments) async {
        expect(executable, 'reg');
        return ProcessResult(
          0,
          0,
          'ProxyEnable    REG_DWORD    0x1\r\n'
              'ProxyServer    REG_SZ    10.0.0.5:3128\r\n',
          '',
        );
      },
    );
    final endpoint = await fromRegistry.resolve();
    expect(endpoint?.host, '10.0.0.5');
    expect(endpoint?.port, 3128);
  });

  test('SystemProxyResolver 解析 macOS scutil', () async {
    final resolver = SystemProxyResolver(
      environment: const {},
      isWindows: false,
      isMacOS: true,
      commandRunner: (executable, arguments) async {
        expect(executable, 'scutil');
        expect(arguments, ['--proxy']);
        return ProcessResult(
          0,
          0,
          'HTTPEnable : 1\nHTTPProxy : mac.proxy\nHTTPPort : 8888\n',
          '',
        );
      },
    );
    final endpoint = await resolver.resolve();
    expect(endpoint?.host, 'mac.proxy');
    expect(endpoint?.port, 8888);
  });

  test('NetworkClientFactory 可创建客户端', () async {
    final client = await NetworkClientFactory.create(
      const NetworkSettings(proxyMode: ProxyMode.direct),
      systemProxyResolver: SystemProxyResolver(environment: const {}),
    );
    addTearDown(client.close);
    expect(client, isNotNull);
  });
}
