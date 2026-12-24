import 'dart:convert';
import 'dart:io';

import '../core/local_instance_paths.dart';
import 'local_instance_runtime.dart';

/// Effective OlivOS WebUI listen endpoint for a local instance.
///
/// Resolved from `conf/basic.json` overlaid with `conf/config.json`, with
/// OlivOS's built-in defaults (`127.0.0.1:20480`) as the base.
class LocalWebUiConfig {
  const LocalWebUiConfig({
    required this.host,
    required this.port,
    this.hasExplicitHost = false,
    this.hasExplicitPort = false,
  });

  static const String defaultHost = '127.0.0.1';
  static const int defaultPort = 20480;

  final String host;
  final int port;

  /// Whether `host` comes from an explicit OlivOS config file entry.
  final bool hasExplicitHost;

  /// Whether `port` comes from an explicit OlivOS config file entry.
  final bool hasExplicitPort;

  LocalWebUiConfig copyWith({
    String? host,
    int? port,
    bool? hasExplicitHost,
    bool? hasExplicitPort,
  }) {
    return LocalWebUiConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      hasExplicitHost: hasExplicitHost ?? this.hasExplicitHost,
      hasExplicitPort: hasExplicitPort ?? this.hasExplicitPort,
    );
  }
}

/// Reads and updates the WebUI listen configuration of local instances.
class LocalWebUiConfigStore {
  const LocalWebUiConfigStore();

  Future<LocalWebUiConfig> read(LocalInstancePaths paths) async {
    var host = LocalWebUiConfig.defaultHost;
    var port = LocalWebUiConfig.defaultPort;
    var explicitHost = false;
    var explicitPort = false;

    void apply(Map<String, dynamic> json) {
      final server = _webUiServerConfig(json);
      if (server == null) return;
      final rawHost = server['host'];
      if (rawHost is String && rawHost.trim().isNotEmpty) {
        host = rawHost.trim();
        explicitHost = true;
      }
      final parsedPort = _parsePort(server['port']);
      if (parsedPort != null) {
        port = parsedPort;
        explicitPort = true;
      }
    }

    final basic = await _readJsonObject(File(paths.basicConfPath));
    if (basic != null) apply(basic);
    final patch = await _readJsonObject(File(paths.patchConfPath));
    if (patch != null) apply(patch);

    return LocalWebUiConfig(
      host: host,
      port: port,
      hasExplicitHost: explicitHost,
      hasExplicitPort: explicitPort,
    );
  }

  /// Writes [port] into `conf/config.json` without touching other fields or
  /// `conf/basic.json`.
  Future<void> writePort(LocalInstancePaths paths, int port) async {
    if (port < 1 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'Port out of range');
    }
    final file = File(paths.patchConfPath);
    Map<String, dynamic> config;
    if (await file.exists()) {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        throw const FormatException('config.json 格式无效');
      }
      config = Map<String, dynamic>.from(decoded);
    } else {
      config = <String, dynamic>{
        'system': <String, dynamic>{'name': 'OlivOS'},
      };
    }
    final rawModels = config['models'];
    final models = rawModels is Map
        ? Map<String, dynamic>.from(rawModels)
        : <String, dynamic>{};
    final rawModel = models['OlivOS_webUI'];
    final model = rawModel is Map
        ? Map<String, dynamic>.from(rawModel)
        : <String, dynamic>{};
    final rawServer = model['server'];
    final server = rawServer is Map
        ? Map<String, dynamic>.from(rawServer)
        : <String, dynamic>{};
    server['port'] = port;
    model['server'] = server;
    models['OlivOS_webUI'] = model;
    config['models'] = models;

    await _writeJsonAtomic(file, config);
  }

  /// Writes [language] into `conf/config.json` as `system.language` without
  /// touching other fields or `conf/basic.json`.
  ///
  /// Does nothing when `config.json` already contains the same language.
  Future<void> writeLanguage(LocalInstancePaths paths, String language) async {
    final normalized = language.trim();
    if (normalized.isEmpty) return;
    final file = File(paths.patchConfPath);
    Map<String, dynamic>? config;
    if (await file.exists()) {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        throw const FormatException('config.json 格式无效');
      }
      final existing = Map<String, dynamic>.from(decoded);
      final rawSystem = existing['system'];
      if (rawSystem is Map && rawSystem['language'] == normalized) {
        return;
      }
      config = existing;
    }
    config ??= <String, dynamic>{
      'system': <String, dynamic>{'name': 'OlivOS'},
    };
    final rawSystem = config['system'];
    final system = rawSystem is Map
        ? Map<String, dynamic>.from(rawSystem)
        : <String, dynamic>{'name': 'OlivOS'};
    system['language'] = normalized;
    config['system'] = system;
    await _writeJsonAtomic(file, config);
  }

  Future<bool> isPortAvailable(String host, int port) =>
      isHostPortAvailable(host, port);
}

Future<void> _writeJsonAtomic(File file, Map<String, dynamic> config) async {
  await file.parent.create(recursive: true);
  final temporary = File(
    '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    await temporary.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(config)}\n',
      flush: true,
    );
    try {
      await temporary.rename(file.path);
    } catch (_) {
      if (await file.exists()) {
        await file.delete();
      }
      await temporary.rename(file.path);
    }
  } finally {
    if (await temporary.exists()) {
      try {
        await temporary.delete();
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }
}

Future<Map<String, dynamic>?> _readJsonObject(File file) async {
  if (!await file.exists()) return null;
  final decoded = jsonDecode(await file.readAsString());
  if (decoded is! Map) {
    throw const FormatException('Invalid OlivOS WebUI configuration');
  }
  return Map<String, dynamic>.from(decoded);
}

Map<dynamic, dynamic>? _webUiServerConfig(Map<String, dynamic> json) {
  final models = json['models'];
  if (models is! Map) return null;
  final direct = models['OlivOS_webUI'];
  final candidates = <dynamic>[];
  if (direct is Map) candidates.add(direct);
  for (final entry in models.values) {
    if (entry is Map && entry['type'] == 'webUI' && entry != direct) {
      candidates.add(entry);
    }
  }
  for (final model in candidates) {
    if (model is! Map) continue;
    final server = model['server'];
    if (server is Map) return server;
  }
  return null;
}

int? _parsePort(Object? raw) {
  int? value;
  if (raw is int) {
    value = raw;
  } else if (raw is num && raw == raw.roundToDouble()) {
    value = raw.toInt();
  } else if (raw is String) {
    value = int.tryParse(raw.trim());
  }
  if (value == null || value < 1 || value > 65535) return null;
  return value;
}

Future<InternetAddress?> _resolveBindAddress(String host) async {
  final normalized = host.trim().toLowerCase();
  if (normalized.isEmpty ||
      normalized == 'localhost' ||
      normalized == '127.0.0.1') {
    return InternetAddress.loopbackIPv4;
  }
  if (normalized == '0.0.0.0') return InternetAddress.anyIPv4;
  if (normalized == '::' || normalized == '[::]') {
    return InternetAddress.anyIPv6;
  }
  if (normalized == '::1' || normalized == '[::1]') {
    return InternetAddress.loopbackIPv6;
  }
  var raw = normalized;
  if (raw.startsWith('[') && raw.endsWith(']')) {
    raw = raw.substring(1, raw.length - 1);
  }
  final parsed = InternetAddress.tryParse(raw);
  if (parsed != null) return parsed;
  try {
    final results = await InternetAddress.lookup(raw);
    return results.isEmpty ? null : results.first;
  } catch (_) {
    return null;
  }
}

/// Checks whether binding [host]:[port] succeeds on this machine.
Future<bool> isHostPortAvailable(String host, int port) async {
  if (port < 1 || port > 65535) return false;
  final address = await _resolveBindAddress(host);
  if (address == null) return false;
  try {
    final socket = await ServerSocket.bind(address, port);
    await socket.close();
    return true;
  } catch (_) {
    return false;
  }
}

/// Finds a free port that can be bound on [host], skipping [excludePorts].
Future<int> findAvailablePortForHost({
  required String host,
  int startPort = LocalWebUiConfig.defaultPort,
  int attempts = 100,
  Set<int> excludePorts = const <int>{},
}) async {
  for (var offset = 0; offset < attempts; offset++) {
    final port = startPort + offset;
    if (port > 65535) break;
    if (excludePorts.contains(port)) continue;
    if (await isHostPortAvailable(host, port)) return port;
  }
  throw LocalInstanceException('无法在 $startPort 起找到可用的本地端口');
}
