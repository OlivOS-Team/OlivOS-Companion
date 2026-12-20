import '../models/general_settings.dart';

enum WindowCloseDecision {
  closeWindowOnly,
  promptLastWindow,
  exitApp,
  minimizeToTray,
}

WindowCloseDecision decideWindowClose({
  required int windowCount,
  required bool trayAvailable,
  required GeneralSettings settings,
}) {
  if (windowCount > 1) return WindowCloseDecision.closeWindowOnly;
  if (!trayAvailable) return WindowCloseDecision.exitApp;
  if (settings.askOnLastWindowClose) {
    return WindowCloseDecision.promptLastWindow;
  }
  return settings.closeLastWindowAction == CloseLastWindowAction.exit
      ? WindowCloseDecision.exitApp
      : WindowCloseDecision.minimizeToTray;
}

/// Coordinates the desktop window-close flow across all open windows.
class WindowCloseController {
  WindowCloseController({
    required this.windowCount,
    required this.acquireTray,
    required this.trayAvailable,
    required this.loadSettings,
    required this.saveSettings,
    required this.prompt,
    required this.closeWindow,
    required this.hideWindow,
    required this.exitApp,
  });

  final Future<int> Function() windowCount;
  final Future<void> Function() acquireTray;
  final bool Function() trayAvailable;
  final Future<GeneralSettings> Function() loadSettings;
  final Future<void> Function(GeneralSettings settings) saveSettings;
  final Future<LastWindowCloseResult?> Function() prompt;
  final Future<void> Function() closeWindow;
  final Future<void> Function() hideWindow;
  final Future<void> Function() exitApp;

  bool _handling = false;

  Future<void> handleCloseRequested() async {
    if (_handling) return;
    _handling = true;
    try {
      final count = await windowCount();
      if (count <= 1 && !trayAvailable()) {
        await acquireTray();
      }
      final settings = await loadSettings();
      final decision = decideWindowClose(
        windowCount: count,
        trayAvailable: trayAvailable(),
        settings: settings,
      );
      switch (decision) {
        case WindowCloseDecision.closeWindowOnly:
          await closeWindow();
        case WindowCloseDecision.exitApp:
          await exitApp();
        case WindowCloseDecision.minimizeToTray:
          await hideWindow();
        case WindowCloseDecision.promptLastWindow:
          final result = await prompt();
          if (result == null) return;
          if (result.dontAskAgain) {
            try {
              final latest = await loadSettings();
              await saveSettings(
                latest.copyWith(
                  askOnLastWindowClose: false,
                  closeLastWindowAction: result.action,
                ),
              );
            } catch (_) {
              // Still perform the chosen action if saving the preference fails.
            }
          }
          if (result.action == CloseLastWindowAction.exit) {
            await exitApp();
          } else {
            await hideWindow();
          }
      }
    } finally {
      _handling = false;
    }
  }
}
