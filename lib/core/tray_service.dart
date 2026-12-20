import 'package:flutter/services.dart';

class TrayMenuItem {
  const TrayMenuItem({
    required this.id,
    required this.label,
    this.separator = false,
  });

  const TrayMenuItem.separator() : id = '', label = '', separator = true;

  final String id;
  final String label;
  final bool separator;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    if (separator) 'separator': true,
  };
}

/// Native tray icon and window close/quit bridge.
class TrayService {
  static const _channel = MethodChannel('olivos_companion/window');

  static Future<void> Function(String action)? _onAction;
  static Future<void> Function()? _onCloseRequested;
  static bool _handlerInstalled = false;

  static void installHandler({
    required Future<void> Function(String action) onAction,
    required Future<void> Function() onCloseRequested,
  }) {
    _onAction = onAction;
    _onCloseRequested = onCloseRequested;
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onTrayAction':
          final action = call.arguments;
          if (action is String) {
            await _onAction?.call(action);
          }
          return null;
        case 'onCloseRequested':
          await _onCloseRequested?.call();
          return null;
      }
      return null;
    });
  }

  static Future<bool> initTray({
    required String iconPath,
    required String tooltip,
  }) async {
    try {
      final result = await _channel.invokeMethod<bool>('initTray', {
        'iconPath': iconPath,
        'tooltip': tooltip,
      });
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> setTrayMenu(List<TrayMenuItem> items) async {
    try {
      await _channel.invokeMethod<void>('setTrayMenu', {
        'items': items.map((item) => item.toJson()).toList(),
      });
    } catch (_) {
      // Tray is optional.
    }
  }

  static Future<void> setCloseToTray(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setCloseToTray', enabled);
    } catch (_) {
      // Tray is optional.
    }
  }

  static Future<void> showWindow() async {
    try {
      await _channel.invokeMethod<void>('showWindow');
    } catch (_) {}
  }

  static Future<void> hideWindow() async {
    try {
      await _channel.invokeMethod<void>('hideWindow');
    } catch (_) {}
  }

  static Future<void> quitApp() async {
    try {
      await _channel.invokeMethod<void>('quitApp');
    } catch (_) {
      // Fallback: exit the Dart process tree.
      SystemChannels.platform.invokeMethod('SystemNavigator.pop');
    }
  }
}
