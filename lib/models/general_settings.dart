/// App-wide preferences that are not tied to local OlivOS instances.
class GeneralSettings {
  const GeneralSettings({this.launchAtStartup = false});

  final bool launchAtStartup;

  GeneralSettings copyWith({bool? launchAtStartup}) {
    return GeneralSettings(
      launchAtStartup: launchAtStartup ?? this.launchAtStartup,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{'launchAtStartup': launchAtStartup};
  }

  factory GeneralSettings.fromJson(Map<String, dynamic> json) {
    return GeneralSettings(
      launchAtStartup: json['launchAtStartup'] is bool
          ? json['launchAtStartup'] as bool
          : false,
    );
  }
}
