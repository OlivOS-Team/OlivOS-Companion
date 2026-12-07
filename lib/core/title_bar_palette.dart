import 'package:material_ui/material_ui.dart';

/// Native title bar colors derived from the WebUI header background.
class TitleBarPalette {
  const TitleBarPalette({
    required this.background,
    required this.foreground,
    required this.dark,
  });

  final Color background;
  final Color foreground;
  final bool dark;

  int get backgroundValue => background.toARGB32() & 0xFFFFFF;
  int get foregroundValue => foreground.toARGB32() & 0xFFFFFF;

  static TitleBarPalette? fromRgb(int? value) {
    if (value == null) return null;
    return fromColor(Color(0xFF000000 | (value & 0xFFFFFF)));
  }

  static TitleBarPalette? fromColor(Color color) {
    final argb = color.toARGB32();
    if (((argb >> 24) & 0xFF) != 0xFF) return null;
    final opaque = Color(0xFF000000 | (argb & 0xFFFFFF));
    final dark =
        ThemeData.estimateBrightnessForColor(opaque) == Brightness.dark;
    return TitleBarPalette(
      background: opaque,
      foreground: dark ? Colors.white : const Color(0xFF20252B),
      dark: dark,
    );
  }

  /// Parses CSS `rgb()` / `rgba()` / hex colors. Transparent colors are invalid.
  static TitleBarPalette? parseCss(String? value) {
    final text = value?.trim();
    if (text == null || text.isEmpty) return null;

    final hex = RegExp(r'^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');
    final hexMatch = hex.firstMatch(text);
    if (hexMatch != null) {
      var digits = hexMatch.group(1)!;
      if (digits.length == 3) {
        digits = digits.split('').map((digit) => '$digit$digit').join();
      }
      if (digits.length == 8) {
        if (int.parse(digits.substring(6), radix: 16) != 0xFF) return null;
        digits = digits.substring(0, 6);
      }
      return fromRgb(int.parse(digits, radix: 16));
    }

    final rgb = RegExp(
      r'^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})'
      r'(?:\s*,\s*([0-9]*\.?[0-9]+))?\s*\)$',
    );
    final match = rgb.firstMatch(text);
    if (match == null) return null;
    final red = int.parse(match.group(1)!);
    final green = int.parse(match.group(2)!);
    final blue = int.parse(match.group(3)!);
    if (red > 255 || green > 255 || blue > 255) return null;
    final alpha = match.group(4);
    if (alpha != null && double.parse(alpha) < 1) return null;
    return fromRgb((red << 16) | (green << 8) | blue);
  }
}
