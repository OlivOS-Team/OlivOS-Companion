import '../core/url_utils.dart';

/// Whether an instance points at an existing WebUI or is managed locally.
enum InstanceKind { remote, local }

/// Configuration for an OlivOS instance managed by this app.
///
/// All paths are stored as absolute paths so moving global defaults does not
/// change an existing instance unexpectedly.
class LocalInstanceConfig {
  const LocalInstanceConfig({
    required this.tag,
    required this.sourceDir,
    required this.instanceDir,
    required this.port,
    this.python = defaultPython,
  });

  static const defaultPython = 'managed:3.11';

  /// OlivOS source tag the instance runs, e.g. `1.0.8-beta.10`.
  final String tag;

  /// Directory of the verified source snapshot used by this instance.
  final String sourceDir;

  /// Directory holding this instance's data/venv/logs.
  final String instanceDir;

  /// Local WebUI port on 127.0.0.1.
  final int port;

  /// `managed:<version>` for managed CPython, or an absolute interpreter path.
  final String python;

  LocalInstanceConfig copyWith({
    String? tag,
    String? sourceDir,
    String? instanceDir,
    int? port,
    String? python,
  }) {
    return LocalInstanceConfig(
      tag: tag ?? this.tag,
      sourceDir: sourceDir ?? this.sourceDir,
      instanceDir: instanceDir ?? this.instanceDir,
      port: port ?? this.port,
      python: python ?? this.python,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'tag': tag,
      'sourceDir': sourceDir,
      'instanceDir': instanceDir,
      'port': port,
      'python': python,
    };
  }

  factory LocalInstanceConfig.fromJson(Map<String, dynamic> json) {
    final tag = json['tag'];
    final sourceDir = json['sourceDir'];
    final instanceDir = json['instanceDir'];
    final port = json['port'];
    final python = json['python'];
    if (tag is! String ||
        sourceDir is! String ||
        instanceDir is! String ||
        port is! int) {
      throw const FormatException('Invalid local instance configuration');
    }
    return LocalInstanceConfig(
      tag: tag,
      sourceDir: sourceDir,
      instanceDir: instanceDir,
      port: port,
      python: python is String && python.trim().isNotEmpty
          ? python.trim()
          : defaultPython,
    );
  }
}

class InstanceProfile {
  const InstanceProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.autoLogin = true,
    this.version,
    this.versionSlogan,
    this.kind = InstanceKind.remote,
    this.local,
  });

  final String id;
  final String name;
  final String baseUrl;
  final bool autoLogin;

  /// Last version reported by the instance's `/api/health`.
  final String? version;
  final String? versionSlogan;

  final InstanceKind kind;
  final LocalInstanceConfig? local;

  bool get isLocal => kind == InstanceKind.local;

  String get origin => originOf(baseUrl);

  String get displayName {
    final currentVersion = version?.trim();
    if (currentVersion == null || currentVersion.isEmpty) return name;

    final currentSlogan = versionSlogan?.trim();
    if (currentSlogan == null || currentSlogan.isEmpty) {
      return '$name · $currentVersion';
    }
    return '$name · $currentVersion - $currentSlogan';
  }

  InstanceProfile copyWith({
    String? name,
    String? baseUrl,
    bool? autoLogin,
    String? version,
    String? versionSlogan,
    InstanceKind? kind,
    LocalInstanceConfig? local,
  }) {
    return InstanceProfile(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      autoLogin: autoLogin ?? this.autoLogin,
      version: version ?? this.version,
      versionSlogan: versionSlogan ?? this.versionSlogan,
      kind: kind ?? this.kind,
      local: local ?? this.local,
    );
  }

  Map<String, Object?> toJson() {
    final json = <String, Object?>{
      'id': id,
      'name': name,
      'baseUrl': baseUrl,
      'autoLogin': autoLogin,
      'kind': kind.name,
    };
    if (version != null) json['version'] = version;
    if (versionSlogan != null) json['versionSlogan'] = versionSlogan;
    if (local != null) json['local'] = local!.toJson();
    return json;
  }

  factory InstanceProfile.fromJson(Map<String, dynamic> json) {
    final rawKind = json['kind'];
    final rawLocal = json['local'];
    return InstanceProfile(
      id: json['id'] as String,
      name: json['name'] as String,
      baseUrl: json['baseUrl'] as String,
      autoLogin: json['autoLogin'] as bool? ?? true,
      version: json['version'] as String?,
      versionSlogan: json['versionSlogan'] as String?,
      kind: rawKind == InstanceKind.local.name
          ? InstanceKind.local
          : InstanceKind.remote,
      local: rawLocal is Map
          ? LocalInstanceConfig.fromJson(Map<String, dynamic>.from(rawLocal))
          : null,
    );
  }
}
