/// One system keep-alive permission/state item.
class KeepAliveFlag {
  const KeepAliveFlag({required this.on, required this.detectable});

  final bool on;
  final bool detectable;
}

/// Snapshot reported by the Android keep-alive channel.
class KeepAliveState {
  const KeepAliveState({
    required this.battery,
    required this.autostart,
    required this.background,
    required this.notifications,
  });

  final KeepAliveFlag battery;
  final KeepAliveFlag autostart;
  final KeepAliveFlag background;
  final KeepAliveFlag notifications;

  /// Undetectable items never force repeat prompts.
  bool get needsPrompt =>
      !battery.on ||
      (autostart.detectable && !autostart.on) ||
      (background.detectable && !background.on);

  factory KeepAliveState.fromMap(Map<Object?, Object?> map) {
    bool readBool(String key, {bool fallback = false}) {
      final value = map[key];
      return value is bool ? value : fallback;
    }

    return KeepAliveState(
      battery: KeepAliveFlag(on: readBool('battery'), detectable: true),
      autostart: KeepAliveFlag(
        on: readBool('autostart'),
        detectable: readBool('autostartDetectable'),
      ),
      background: KeepAliveFlag(
        on: readBool('background'),
        detectable: readBool('backgroundDetectable'),
      ),
      notifications: KeepAliveFlag(
        on: readBool('notificationsEnabled', fallback: true),
        detectable: true,
      ),
    );
  }
}
