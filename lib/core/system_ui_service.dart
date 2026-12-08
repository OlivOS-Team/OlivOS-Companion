import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Applies the Android status bar accent while keeping navigation bar colors
/// tied to the Flutter theme.
class SystemUiService {
  static Color? _accentColor;
  static Object? _accentOwner;
  static bool _accentDark = false;
  static bool _baseDark = false;
  static Color _baseNavigationBarColor = Colors.black;
  static Color _baseNavigationBarDividerColor = Colors.black;

  static Color? get accentColor => _accentColor;

  static void applyBase({
    required bool dark,
    required Color navigationBarColor,
    required Color navigationBarDividerColor,
  }) {
    _baseDark = dark;
    _baseNavigationBarColor = navigationBarColor;
    _baseNavigationBarDividerColor = navigationBarDividerColor;
    _apply();
  }

  static void applyAccent({
    required Object owner,
    required Color color,
    required bool dark,
  }) {
    _accentOwner = owner;
    _accentColor = color;
    _accentDark = dark;
    _apply();
  }

  static void clearAccent({required Object owner}) {
    if (!identical(_accentOwner, owner)) return;
    _accentOwner = null;
    _accentColor = null;
    _apply();
  }

  static void _apply() {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final accent = _accentColor;
    final statusBarDark = accent == null ? _baseDark : _accentDark;
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: accent ?? Colors.transparent,
        statusBarIconBrightness: statusBarDark
            ? Brightness.light
            : Brightness.dark,
        statusBarBrightness: statusBarDark ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: _baseNavigationBarColor,
        systemNavigationBarDividerColor: _baseNavigationBarDividerColor,
        systemNavigationBarIconBrightness: _baseDark
            ? Brightness.light
            : Brightness.dark,
      ),
    );
  }
}
