/// OlivOS source release channel.
enum SourceChannel { stable, beta, rolling }

/// User settings and overrides for local OlivOS instances.
///
/// Null or empty paths mean the platform default is used (see
/// `AppPaths.defaultLocalRootDirectory` and `LocalDirectories.resolve`).
class LocalStorageSettings {
  const LocalStorageSettings({
    this.sourcesDir,
    this.instancesDir,
    this.runtimeDir,
    this.cacheDir,
    this.sourceChannel = SourceChannel.stable,
    this.autoCheckUpdates = true,
  });

  final String? sourcesDir;
  final String? instancesDir;
  final String? runtimeDir;
  final String? cacheDir;
  final SourceChannel sourceChannel;
  final bool autoCheckUpdates;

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
    SourceChannel? sourceChannel,
    bool? autoCheckUpdates,
  }) {
    return LocalStorageSettings(
      sourcesDir: sourcesDir ?? this.sourcesDir,
      instancesDir: instancesDir ?? this.instancesDir,
      runtimeDir: runtimeDir ?? this.runtimeDir,
      cacheDir: cacheDir ?? this.cacheDir,
      sourceChannel: sourceChannel ?? this.sourceChannel,
      autoCheckUpdates: autoCheckUpdates ?? this.autoCheckUpdates,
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
    json['sourceChannel'] = sourceChannel.name;
    json['autoCheckUpdates'] = autoCheckUpdates;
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
      sourceChannel: switch (json['sourceChannel']) {
        'beta' => SourceChannel.beta,
        'rolling' => SourceChannel.rolling,
        _ => SourceChannel.stable,
      },
      autoCheckUpdates: json['autoCheckUpdates'] is bool
          ? json['autoCheckUpdates'] as bool
          : true,
    );
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
