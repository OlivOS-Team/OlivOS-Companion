/// User overrides for local OlivOS instance directories.
///
/// Null or empty values mean the platform default is used (see
/// `AppPaths.defaultLocalRootDirectory` and `LocalDirectories.resolve`).
class LocalStorageSettings {
  const LocalStorageSettings({
    this.sourcesDir,
    this.instancesDir,
    this.runtimeDir,
    this.cacheDir,
  });

  final String? sourcesDir;
  final String? instancesDir;
  final String? runtimeDir;
  final String? cacheDir;

  bool get hasOverrides =>
      _nonEmpty(sourcesDir) != null ||
      _nonEmpty(instancesDir) != null ||
      _nonEmpty(runtimeDir) != null ||
      _nonEmpty(cacheDir) != null;

  LocalStorageSettings copyWith({
    String? sourcesDir,
    String? instancesDir,
    String? runtimeDir,
    String? cacheDir,
  }) {
    return LocalStorageSettings(
      sourcesDir: sourcesDir ?? this.sourcesDir,
      instancesDir: instancesDir ?? this.instancesDir,
      runtimeDir: runtimeDir ?? this.runtimeDir,
      cacheDir: cacheDir ?? this.cacheDir,
    );
  }

  Map<String, Object?> toJson() {
    final json = <String, Object?>{};
    final sources = _nonEmpty(sourcesDir);
    final instances = _nonEmpty(instancesDir);
    final runtime = _nonEmpty(runtimeDir);
    final cache = _nonEmpty(cacheDir);
    if (sources != null) json['sourcesDir'] = sources;
    if (instances != null) json['instancesDir'] = instances;
    if (runtime != null) json['runtimeDir'] = runtime;
    if (cache != null) json['cacheDir'] = cache;
    return json;
  }

  factory LocalStorageSettings.fromJson(Map<String, dynamic> json) {
    String? read(String key) {
      final value = json[key];
      return value is String ? _nonEmpty(value) : null;
    }

    return LocalStorageSettings(
      sourcesDir: read('sourcesDir'),
      instancesDir: read('instancesDir'),
      runtimeDir: read('runtimeDir'),
      cacheDir: read('cacheDir'),
    );
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
