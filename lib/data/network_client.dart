import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../models/network_settings.dart';

/// A resolved HTTP(S) proxy endpoint.
class ProxyEndpoint {
  const ProxyEndpoint({
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  final String host;
  final int port;
  final String? username;
  final String? password;

  /// Parses `host:port` or `http(s)://[user:pass@]host:port`.
  static ProxyEndpoint? parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final withScheme = trimmed.contains('://') ? trimmed : 'http://$trimmed';
    final uri = Uri.tryParse(withScheme);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    if (port <= 0 || port > 65535) return null;
    String? username;
    String? password;
    if (uri.userInfo.isNotEmpty) {
      final parts = uri.userInfo.split(':');
      username = Uri.decodeComponent(parts.first);
      if (parts.length > 1) {
        password = Uri.decodeComponent(parts.sublist(1).join(':'));
      }
    }
    return ProxyEndpoint(
      host: uri.host,
      port: port,
      username: username,
      password: password,
    );
  }

  @override
  String toString() => '$host:$port';
}

/// Parses a Windows `ProxyServer` registry value.
///
/// Supports both `host:port` and per-protocol lists such as
/// `http=host:port;https=host:port;socks=host:port`.
ProxyEndpoint? parseWindowsProxyServer(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  final trimmed = value.trim();
  if (!trimmed.contains('=')) return ProxyEndpoint.parse(trimmed);
  final entries = <String, String>{};
  for (final part in trimmed.split(';')) {
    final separator = part.indexOf('=');
    if (separator <= 0) continue;
    entries[part.substring(0, separator).trim().toLowerCase()] = part
        .substring(separator + 1)
        .trim();
  }
  return ProxyEndpoint.parse(entries['https'] ?? entries['http'] ?? '');
}

/// Parses macOS `scutil --proxy` output.
ProxyEndpoint? parseScutilProxyOutput(String output) {
  final values = <String, String>{};
  for (final line in output.split('\n')) {
    final separator = line.indexOf(':');
    if (separator <= 0) continue;
    values[line.substring(0, separator).trim()] = line
        .substring(separator + 1)
        .trim();
  }
  bool enabled(String key) => values[key] == '1';
  String? host;
  String? port;
  if (enabled('HTTPSEnable')) {
    host = values['HTTPSProxy'];
    port = values['HTTPSPort'];
  } else if (enabled('HTTPEnable')) {
    host = values['HTTPProxy'];
    port = values['HTTPPort'];
  }
  if (host == null || host.isEmpty || port == null || port.isEmpty) {
    return null;
  }
  final parsedPort = int.tryParse(port);
  if (parsedPort == null || parsedPort <= 0 || parsedPort > 65535) {
    return null;
  }
  return ProxyEndpoint(host: host, port: parsedPort);
}

ProxyEndpoint? _proxyFromEnvironment(Map<String, String> environment) {
  for (final key in const [
    'https_proxy',
    'HTTPS_PROXY',
    'http_proxy',
    'HTTP_PROXY',
  ]) {
    final endpoint = ProxyEndpoint.parse(environment[key] ?? '');
    if (endpoint != null) return endpoint;
  }
  return null;
}

typedef CommandRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Resolves the operating system's configured proxy endpoint.
class SystemProxyResolver {
  SystemProxyResolver({
    Map<String, String>? environment,
    bool? isWindows,
    bool? isMacOS,
    CommandRunner? commandRunner,
  }) : environment = environment ?? Platform.environment,
       isWindows = isWindows ?? Platform.isWindows,
       isMacOS = isMacOS ?? Platform.isMacOS,
       _commandRunner = commandRunner ?? Process.run;

  final Map<String, String> environment;
  final bool isWindows;
  final bool isMacOS;
  final CommandRunner _commandRunner;

  Future<ProxyEndpoint?> resolve() async {
    final fromEnvironment = _proxyFromEnvironment(environment);
    if (fromEnvironment != null) return fromEnvironment;

    if (isWindows) {
      try {
        final key =
            r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
        final result = await _commandRunner('reg', ['query', key]);
        if (result.exitCode == 0) {
          final output = '${result.stdout}';
          final enabled = RegExp(
            r'ProxyEnable\s+REG_DWORD\s+0x1\b',
            caseSensitive: false,
          ).hasMatch(output);
          if (enabled) {
            final match = RegExp(
              r'ProxyServer\s+REG_SZ\s+(.+)',
              caseSensitive: false,
            ).firstMatch(output);
            final endpoint = parseWindowsProxyServer(match?.group(1)?.trim());
            if (endpoint != null) return endpoint;
          }
        }
      } catch (_) {
        // Fall through to no proxy.
      }
    } else if (isMacOS) {
      try {
        final result = await _commandRunner('scutil', const ['--proxy']);
        if (result.exitCode == 0) {
          final endpoint = parseScutilProxyOutput('${result.stdout}');
          if (endpoint != null) return endpoint;
        }
      } catch (_) {
        // Fall through to no proxy.
      }
    }
    return null;
  }
}

bool isBypassedHost(String host, String bypassList) {
  final normalizedHost = host.toLowerCase();
  for (final entry in bypassList.split(',')) {
    var pattern = entry.trim().toLowerCase();
    if (pattern.isEmpty) continue;
    if (pattern == '*') return true;
    final colon = pattern.lastIndexOf(':');
    if (colon > 0 && !pattern.contains(']') && pattern.indexOf(':') == colon) {
      // Strip a trailing :port when it is not an IPv6 literal.
      final maybePort = int.tryParse(pattern.substring(colon + 1));
      if (maybePort != null) pattern = pattern.substring(0, colon);
    }
    if (normalizedHost == pattern) return true;
    if (pattern.startsWith('.') && normalizedHost.endsWith(pattern)) {
      return true;
    }
    if (normalizedHost.endsWith('.$pattern')) return true;
  }
  return false;
}

String proxyDirectiveFor(
  ProxyEndpoint? endpoint, {
  required String host,
  required String bypassList,
}) {
  if (endpoint == null) return 'DIRECT';
  if (isBypassedHost(host, bypassList)) return 'DIRECT';
  return 'PROXY ${endpoint.host}:${endpoint.port}';
}

/// Resolves the proxy endpoint for [settings] (for child process env vars).
Future<ProxyEndpoint?> resolveProxyEndpoint(
  NetworkSettings settings, {
  SystemProxyResolver? systemProxyResolver,
}) async {
  switch (settings.proxyMode) {
    case ProxyMode.direct:
      return null;
    case ProxyMode.manual:
      return ProxyEndpoint.parse(settings.proxyUrl);
    case ProxyMode.system:
      return (systemProxyResolver ?? SystemProxyResolver()).resolve();
  }
}

/// Creates HTTP clients honouring [NetworkSettings].
class NetworkClientFactory {
  static Future<http.Client> create(
    NetworkSettings settings, {
    SystemProxyResolver? systemProxyResolver,
  }) async {
    final endpoint = await resolveProxyEndpoint(
      settings,
      systemProxyResolver: systemProxyResolver,
    );

    final httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    httpClient.findProxy = (uri) => proxyDirectiveFor(
      endpoint,
      host: uri.host,
      bypassList: settings.proxyBypass,
    );
    final activeEndpoint = endpoint;
    if (activeEndpoint != null && activeEndpoint.username != null) {
      final credentials = HttpClientBasicCredentials(
        activeEndpoint.username!,
        activeEndpoint.password ?? '',
      );
      httpClient.authenticateProxy = (host, port, scheme, realm) async {
        httpClient.addProxyCredentials(host, port, realm ?? '', credentials);
        return true;
      };
    }
    return IOClient(httpClient);
  }
}
