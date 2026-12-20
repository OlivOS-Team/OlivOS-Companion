/// Software update channel for Companion itself.
///
/// Independent from the OlivOS source update channel stored in
/// [LocalStorageSettings.sourceChannel].
enum AppUpdateChannel {
  stable,
  beta;

  static AppUpdateChannel parse(Object? value) =>
      value == AppUpdateChannel.beta.name
      ? AppUpdateChannel.beta
      : AppUpdateChannel.stable;
}

/// Application-level update preferences stored under `appUpdate`.
class AppUpdateSettings {
  const AppUpdateSettings({
    this.autoCheckOnStartup = true,
    this.channel = AppUpdateChannel.stable,
  });

  final bool autoCheckOnStartup;
  final AppUpdateChannel channel;

  AppUpdateSettings copyWith({
    bool? autoCheckOnStartup,
    AppUpdateChannel? channel,
  }) {
    return AppUpdateSettings(
      autoCheckOnStartup: autoCheckOnStartup ?? this.autoCheckOnStartup,
      channel: channel ?? this.channel,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'autoCheckOnStartup': autoCheckOnStartup,
      'channel': channel.name,
    };
  }

  factory AppUpdateSettings.fromJson(Map<String, dynamic> json) {
    return AppUpdateSettings(
      autoCheckOnStartup: json['autoCheckOnStartup'] is bool
          ? json['autoCheckOnStartup'] as bool
          : true,
      channel: AppUpdateChannel.parse(json['channel']),
    );
  }
}
