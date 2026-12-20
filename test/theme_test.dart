import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';

void main() {
  test('提示条关闭按钮使用与面板对比清晰的弱化文字色', () {
    final light = buildOlivOSTheme(Brightness.light);
    final dark = buildOlivOSTheme(Brightness.dark);

    expect(light.snackBarTheme.closeIconColor, OlivOSColors.light.muted);
    expect(dark.snackBarTheme.closeIconColor, OlivOSColors.dark.muted);
    expect(
      light.snackBarTheme.closeIconColor,
      isNot(light.colorScheme.onInverseSurface),
    );
    expect(
      dark.snackBarTheme.closeIconColor,
      isNot(dark.colorScheme.onInverseSurface),
    );
  });
}
