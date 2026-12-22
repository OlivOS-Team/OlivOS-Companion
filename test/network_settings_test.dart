import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/models/network_settings.dart';

void main() {
  final githubArchive = Uri.parse(
    'https://github.com/OlivOS-Team/OlivOS/archive/refs/tags/1.0.8-beta.10.zip',
  );

  test('默认网络设置：跟随系统代理、源码下载直连', () {
    const settings = NetworkSettings();

    expect(settings.proxyMode, ProxyMode.system);
    expect(settings.downloadSourceId, NetworkSettings.directSourceId);
    expect(settings.proxyBypass, contains('127.0.0.1'));
    expect(settings.proxyStations, hasLength(7));
    expect(settings.proxyStations.map((station) => station.id).toList(), [
      'gh-proxy-com',
      'ghfast-top',
      'gh-proxy-org',
      'fastgit-cc',
      'hub-ddayh',
      'gh-monlor',
      'xsadwsd-kdns-fr',
    ]);
    expect(settings.proxyStations.map((station) => station.url).toList(), [
      'https://gh-proxy.com/',
      'https://ghfast.top/',
      'https://gh-proxy.org/',
      'https://fastgit.cc/',
      'https://hub.ddayh.com/',
      'https://gh.monlor.com/',
      'https://xsadwsd.kdns.fr/',
    ]);

    final routes = settings.downloadRoutes(githubArchive);
    expect(routes.map((r) => r.id).toList(), [
      'direct',
      'gh-proxy-com',
      'ghfast-top',
      'gh-proxy-org',
      'fastgit-cc',
      'hub-ddayh',
      'gh-monlor',
      'xsadwsd-kdns-fr',
    ]);
    expect(routes.first.uri, githubArchive);
    expect(
      routes[1].uri.toString(),
      startsWith('https://gh-proxy.com/https://github.com/'),
    );
  });

  test('选中代理站时优先使用，随后回退到其它站点与直连', () {
    const settings = NetworkSettings(downloadSourceId: 'ghfast-top');

    final routes = settings.downloadRoutes(githubArchive);
    expect(routes.map((r) => r.id).toList(), [
      'ghfast-top',
      'gh-proxy-com',
      'gh-proxy-org',
      'fastgit-cc',
      'hub-ddayh',
      'gh-monlor',
      'xsadwsd-kdns-fr',
      'direct',
    ]);
  });

  test('旧版内置代理站设置会补充新增站点并保留启用状态', () {
    final restored = NetworkSettings.fromJson({
      'proxyStations': [
        {
          'id': 'gh-proxy-com',
          'name': 'GH-Proxy (gh-proxy.com)',
          'type': 'prefix',
          'url': 'https://gh-proxy.com/',
          'priority': 10,
          'enabled': false,
        },
        {
          'id': 'ghfast-top',
          'name': 'GHFast (ghfast.top)',
          'type': 'prefix',
          'url': 'https://ghfast.top/',
          'priority': 20,
          'enabled': true,
        },
      ],
    });

    expect(restored.proxyStations.map((station) => station.id).toList(), [
      'gh-proxy-com',
      'ghfast-top',
      'gh-proxy-org',
      'fastgit-cc',
      'hub-ddayh',
      'gh-monlor',
      'xsadwsd-kdns-fr',
    ]);
    expect(restored.proxyStations.first.enabled, isFalse);
    expect(restored.proxyStations[2].url, 'https://gh-proxy.org/');
  });

  test('旧版完整内置代理站列表会移除下架站点并更新定义', () {
    final restored = NetworkSettings.fromJson({
      'downloadSourceId': 'githubproxy-cc',
      'proxyStations': [
        {
          'id': 'gh-proxy-com',
          'name': 'GH-Proxy (gh-proxy.com)',
          'type': 'prefix',
          'url': 'https://gh-proxy.com/',
          'priority': 10,
          'enabled': false,
        },
        {
          'id': 'ghfast-top',
          'name': 'GHFast (ghfast.top)',
          'type': 'prefix',
          'url': 'https://ghfast.top/',
          'priority': 20,
          'enabled': true,
        },
        {
          'id': 'gh-proxy-org',
          'name': 'GH-Proxy (gh-proxy.org)',
          'type': 'prefix',
          'url': 'https://gh-proxy.org/',
          'priority': 30,
          'enabled': true,
        },
        {
          'id': 'ghproxy-net',
          'name': 'GHProxy (ghproxy.net)',
          'type': 'prefix',
          'url': 'https://ghproxy.net/',
          'priority': 40,
          'enabled': true,
        },
        {
          'id': 'githubproxy-cc',
          'name': 'GitHubProxy (githubproxy.cc)',
          'type': 'prefix',
          'url': 'https://githubproxy.cc/',
          'priority': 50,
          'enabled': true,
        },
        {
          'id': 'fastgit-cc',
          'name': 'FastGit (fastgit.cc)',
          'type': 'prefix',
          'url': 'https://fastgit.cc/',
          'priority': 60,
          'enabled': true,
        },
      ],
    });

    expect(restored.proxyStations.map((station) => station.id).toList(), [
      'gh-proxy-com',
      'ghfast-top',
      'gh-proxy-org',
      'fastgit-cc',
      'hub-ddayh',
      'gh-monlor',
      'xsadwsd-kdns-fr',
    ]);
    expect(restored.proxyStations.first.enabled, isFalse);
    expect(restored.proxyStations[3].priority, 40);
    expect(restored.downloadSourceId, NetworkSettings.directSourceId);
  });

  test('关闭自动回退时只保留选中的路线', () {
    const settings = NetworkSettings(
      downloadSourceId: 'gh-proxy-com',
      autoFallback: false,
    );

    final routes = settings.downloadRoutes(githubArchive);
    expect(routes.map((r) => r.id).toList(), ['gh-proxy-com']);
  });

  test('代理站只对 appliesToHosts 内的域名生效', () {
    const station = ProxyStation(
      id: 'custom',
      name: 'Custom',
      type: ProxyStationType.prefix,
      url: 'https://mirror.example/',
      appliesToHosts: ['raw.githubusercontent.com'],
      enabled: true,
    );
    const settings = NetworkSettings(
      downloadSourceId: 'direct',
      proxyStations: [station],
    );

    final routes = settings.downloadRoutes(githubArchive);
    expect(routes.map((r) => r.id).toList(), ['direct']);

    final rawRoutes = settings.downloadRoutes(
      Uri.parse('https://raw.githubusercontent.com/OlivOS-Team/OlivOS/main/x'),
    );
    expect(rawRoutes.map((r) => r.id).toList(), ['direct', 'custom']);
  });

  test('模板型代理站替换占位符', () {
    const station = ProxyStation(
      id: 'template',
      name: 'Template',
      type: ProxyStationType.template,
      url: 'https://mirror.example/{owner}/{repo}/{tag}.zip?src={url}',
    );

    final uri = station.buildUri(
      githubArchive,
      variables: const {
        'owner': 'OlivOS-Team',
        'repo': 'OlivOS',
        'tag': '1.0.8-beta.10',
      },
    );

    expect(uri, isNotNull);
    expect(uri!.scheme, 'https');
    expect(uri.host, 'mirror.example');
    expect(uri.path, '/OlivOS-Team/OlivOS/1.0.8-beta.10.zip');
    expect(uri.queryParameters['src'], githubArchive.toString());
  });

  test('拒绝非 HTTPS 的代理站 URL', () {
    const station = ProxyStation(
      id: 'http',
      name: 'HTTP',
      type: ProxyStationType.prefix,
      url: 'http://mirror.example/',
    );

    expect(station.buildUri(githubArchive), isNull);
  });

  test('JSON 往返保留代理与代理站设置', () {
    const settings = NetworkSettings(
      proxyMode: ProxyMode.manual,
      proxyUrl: 'http://127.0.0.1:7890',
      proxyBypass: 'localhost',
      downloadSourceId: 'custom',
      autoFallback: false,
      proxyStations: [
        ProxyStation(
          id: 'custom',
          name: 'Custom',
          type: ProxyStationType.template,
          url: 'https://mirror.example/{url}',
          appliesToHosts: ['github.com'],
          priority: 5,
          enabled: false,
        ),
      ],
    );

    final restored = NetworkSettings.fromJson(
      Map<String, dynamic>.from(settings.toJson()),
    );

    expect(restored.proxyMode, ProxyMode.manual);
    expect(restored.proxyUrl, 'http://127.0.0.1:7890');
    expect(restored.proxyBypass, 'localhost');
    expect(restored.downloadSourceId, 'custom');
    expect(restored.autoFallback, isFalse);
    expect(restored.proxyStations, hasLength(1));
    expect(restored.proxyStations.single.type, ProxyStationType.template);
    expect(restored.proxyStations.single.enabled, isFalse);
    expect(restored.proxyStations.single.priority, 5);
  });

  test('默认代理站适用于 GitHub API，且 PyPI 镜像地址可持久化', () {
    expect(ProxyStation.defaultAppliesToHosts, contains('api.github.com'));
    const settings = NetworkSettings(
      downloadSourceId: 'gh-proxy-com',
      pypiIndexUrl: 'https://mirrors.aliyun.com/pypi/simple/',
    );

    final apiRoutes = settings.downloadRoutes(
      Uri.parse('https://api.github.com/repos/OlivOS-Team/OlivOS/tags'),
    );
    expect(apiRoutes.first.id, 'gh-proxy-com');
    expect(
      apiRoutes.first.uri.toString(),
      startsWith('https://gh-proxy.com/https://api.github.com/'),
    );

    final restored = NetworkSettings.fromJson(
      Map<String, dynamic>.from(settings.toJson()),
    );
    expect(restored.pypiIndexUrl, 'https://mirrors.aliyun.com/pypi/simple/');
  });
}
