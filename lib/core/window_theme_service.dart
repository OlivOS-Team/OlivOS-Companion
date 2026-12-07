import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the native window title bar in sync with the Flutter theme.
class WindowThemeService {
  static const _channel = MethodChannel('olivos_companion/window');
  static Object? _accentOwner;

  static bool get _supportsTitleBarColors =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS;

  @visibleForTesting
  static void debugReset() {
    _accentOwner = null;
  }

  static Future<int?> refreshRate() async {
    try {
      final hz = await _channel.invokeMethod<int>('getRefreshRate');
      if (hz == null || hz <= 1) return null;
      return hz;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setDark(bool dark) async {
    if (!_supportsTitleBarColors) return;
    try {
      await _channel.invokeMethod<void>('setTitleBarTheme', dark);
    } catch (_) {
      // The window may be unavailable during shutdown.
    }
  }

  /// Applies a temporary title bar color while a WebView is active.
  static Future<void> setTitleBarAccent({
    required Object owner,
    required int color,
    required int textColor,
    required bool dark,
  }) async {
    if (!_supportsTitleBarColors) return;
    _accentOwner = owner;
    try {
      await _channel.invokeMethod<void>('setTitleBarAccent', {
        'color': color & 0xFFFFFF,
        'textColor': textColor & 0xFFFFFF,
        'dark': dark,
      });
    } catch (_) {
      // Keep the normal title bar if the native side is unavailable.
    }
  }

  /// Clears the accent only if [owner] still owns the current override.
  static Future<void> clearTitleBarAccent({required Object owner}) async {
    if (!_supportsTitleBarColors || !identical(_accentOwner, owner)) return;
    _accentOwner = null;
    try {
      await _channel.invokeMethod<void>('clearTitleBarAccent');
    } catch (_) {
      // The window may be unavailable during shutdown.
    }
  }

  static Future<void> setLaunchSplashActive(bool active) async {
    if (!_supportsTitleBarColors) return;
    try {
      await _channel.invokeMethod<void>('setLaunchSplashActive', active);
    } catch (_) {
      // The window may be unavailable during shutdown.
    }
  }
}
