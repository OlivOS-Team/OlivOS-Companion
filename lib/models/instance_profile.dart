import '../core/source_version.dart';
import '../core/url_utils.dart';

/// Whether an instance points at an existing WebUI or is managed locally.
enum InstanceKind { remote, local }

/// How a local OlivOS instance obtains its runnable application code.
enum LocalRuntimeMode {
  source,
  release;

  static LocalRuntimeMode parse(Object? value) => value == release.name
      ? LocalRuntimeMode.release
      : LocalRuntimeMode.source;
}

const Object _unset = Object();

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
    this.runtimeMode = LocalRuntimeMode.source,
    this.executablePath,
    this.commitSha,
    this.autoStart = false,
  });

  static const defaultPython = 'managed:3.11';

  /// OlivOS version the instance runs: a tag such as `1.0.8-beta.10`, or the
  /// reserved rolling version id `main`.
  final String tag;

  /// Resolved commit for rolling versions; null for regular tag instances.
  final String? commitSha;

  bool get isRollingVersion => isRollingVersionTag(tag);

  /// Directory of the verified source snapshot used by this instance.
  /// Empty for release-mode instances.
  final String sourceDir;

  /// Directory holding this instance's data/venv/runtime/logs.
  final String instanceDir;

  /// Local WebUI port on 127.0.0.1.
  final int port;

  /// `managed:<version>` for managed CPython, or an absolute interpreter path.
  final String python;

  /// Source-tree runtime or downloaded CLI release executable.
  final LocalRuntimeMode runtimeMode;

  /// Absolute CLI executable path for [LocalRuntimeMode.release].
  final String? executablePath;

  /// Whether Companion starts this instance automatically after app launch.
  final bool autoStart;

  bool get isRelease => runtimeMode == LocalRuntimeMode.release;

  LocalInstanceConfig copyWith({
    String? tag,
    String? sourceDir,
    String? instanceDir,
    int? port,
    String? python,
    LocalRuntimeMode? runtimeMode,
    Object? executablePath = _unset,
    Object? commitSha = _unset,
    bool? autoStart,
  }) {
    return LocalInstanceConfig(
      tag: tag ?? this.tag,
      sourceDir: sourceDir ?? this.sourceDir,
      instanceDir: instanceDir ?? this.instanceDir,
      port: port ?? this.port,
      python: python ?? this.python,
      runtimeMode: runtimeMode ?? this.runtimeMode,
      executablePath: identical(executablePath, _unset)
          ? this.executablePath
          : executablePath as String?,
      commitSha: identical(commitSha, _unset)
          ? this.commitSha
          : commitSha as String?,
      autoStart: autoStart ?? this.autoStart,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'tag': tag,
      'sourceDir': sourceDir,
      'instanceDir': instanceDir,
      'port': port,
      'python': python,
      'runtimeMode': runtimeMode.name,
      'executablePath': ?executablePath,
      'commitSha': ?commitSha,
      if (autoStart) 'autoStart': true,
    };
  }

  factory LocalInstanceConfig.fromJson(Map<String, dynamic> json) {
    final tag = json['tag'];
    final sourceDir = json['sourceDir'];
    final instanceDir = json['instanceDir'];
    final port = json['port'];
    final python = json['python'];
    final runtimeMode = LocalRuntimeMode.parse(json['runtimeMode']);
    final executablePath = json['executablePath'];
    final rawCommitSha = json['commitSha'];
    final commitSha = rawCommitSha is String && rawCommitSha.trim().isNotEmpty
        ? rawCommitSha.trim()
        : null;
    final autoStart = json['autoStart'] == true;
    if (tag is! String || instanceDir is! String || port is! int) {
      throw const FormatException('Invalid local instance configuration');
    }
    if (runtimeMode == LocalRuntimeMode.source && sourceDir is! String) {
      throw const FormatException('Invalid local instance configuration');
    }
    return LocalInstanceConfig(
      tag: tag,
      sourceDir: sourceDir is String ? sourceDir : '',
      instanceDir: instanceDir,
      port: port,
      python: python is String && python.trim().isNotEmpty
          ? python.trim()
          : defaultPython,
      runtimeMode: runtimeMode,
      executablePath:
          executablePath is String && executablePath.trim().isNotEmpty
          ? executablePath.trim()
          : null,
      commitSha: commitSha,
      autoStart: autoStart,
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
