/// Action performed when closing the last window without asking.
enum CloseLastWindowAction {
  minimizeToTray,
  exit;

  static CloseLastWindowAction parse(Object? value) =>
      value == CloseLastWindowAction.exit.name
      ? CloseLastWindowAction.exit
      : CloseLastWindowAction.minimizeToTray;
}

class LastWindowCloseResult {
  const LastWindowCloseResult({
    required this.action,
    required this.dontAskAgain,
  });

  final CloseLastWindowAction action;
  final bool dontAskAgain;
}

/// App-wide preferences that are not tied to local OlivOS instances.
class GeneralSettings {
  const GeneralSettings({
    this.launchAtStartup = false,
    this.showInstanceAddress = false,
    this.askOnLastWindowClose = true,
    this.closeLastWindowAction = CloseLastWindowAction.minimizeToTray,
  });

  final bool launchAtStartup;
  final bool showInstanceAddress;
  final bool askOnLastWindowClose;
  final CloseLastWindowAction closeLastWindowAction;

  GeneralSettings copyWith({
    bool? launchAtStartup,
    bool? showInstanceAddress,
    bool? askOnLastWindowClose,
    CloseLastWindowAction? closeLastWindowAction,
  }) {
    return GeneralSettings(
      launchAtStartup: launchAtStartup ?? this.launchAtStartup,
      showInstanceAddress: showInstanceAddress ?? this.showInstanceAddress,
      askOnLastWindowClose: askOnLastWindowClose ?? this.askOnLastWindowClose,
      closeLastWindowAction:
          closeLastWindowAction ?? this.closeLastWindowAction,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'launchAtStartup': launchAtStartup,
      'showInstanceAddress': showInstanceAddress,
      'askOnLastWindowClose': askOnLastWindowClose,
      'closeLastWindowAction': closeLastWindowAction.name,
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
      askOnLastWindowClose: json['askOnLastWindowClose'] is bool
          ? json['askOnLastWindowClose'] as bool
          : true,
      closeLastWindowAction: CloseLastWindowAction.parse(
        json['closeLastWindowAction'],
      ),
    );
  }
}
