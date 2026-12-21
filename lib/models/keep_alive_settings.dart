class KeepAliveSettings {
  const KeepAliveSettings({this.dontAsk = false});

  final bool dontAsk;

  factory KeepAliveSettings.fromJson(Map<String, dynamic> json) {
    return KeepAliveSettings(dontAsk: json['dontAsk'] == true);
  }

  Map<String, Object?> toJson() => <String, Object?>{'dontAsk': dontAsk};
}
