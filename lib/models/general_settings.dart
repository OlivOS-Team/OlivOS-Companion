/// App-wide preferences that are not tied to local OlivOS instances.
class GeneralSettings {
  const GeneralSettings({
    this.launchAtStartup = false,
    this.showInstanceAddress = false,
  });

  final bool launchAtStartup;
  final bool showInstanceAddress;

  GeneralSettings copyWith({bool? launchAtStartup, bool? showInstanceAddress}) {
    return GeneralSettings(
      launchAtStartup: launchAtStartup ?? this.launchAtStartup,
      showInstanceAddress: showInstanceAddress ?? this.showInstanceAddress,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'launchAtStartup': launchAtStartup,
      'showInstanceAddress': showInstanceAddress,
    };
  }

  factory GeneralSettings.fromJson(Map<String, dynamic> json) {
    return GeneralSettings(
      launchAtStartup: json['launchAtStartup'] is bool
          ? json['launchAtStartup'] as bool
          : false,
      showInstanceAddress: json['showInstanceAddress'] is bool
          ? json['showInstanceAddress'] as bool
          : false,
    );
  }
}
