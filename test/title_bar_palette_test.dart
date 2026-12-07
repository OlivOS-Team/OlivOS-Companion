import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/title_bar_palette.dart';

void main() {
  test('深色 header 使用白色标题文字', () {
    final palette = TitleBarPalette.fromRgb(0x001722);

    expect(palette, isNotNull);
    expect(palette!.backgroundValue, 0x001722);
    expect(palette.foregroundValue, 0xFFFFFF);
    expect(palette.dark, isTrue);
  });

  test('浅色 header 使用深色标题文字', () {
    final palette = TitleBarPalette.parseCss('rgb(243, 240, 231)');

    expect(palette, isNotNull);
    expect(palette!.backgroundValue, 0xF3F0E7);
    expect(palette.foregroundValue, 0x20252B);
    expect(palette.dark, isFalse);
  });

  test('品牌蓝 header 使用浅色标题文字', () {
    final palette = TitleBarPalette.fromRgb(0x00A0EA);

    expect(palette, isNotNull);
    expect(palette!.foregroundValue, 0xFFFFFF);
    expect(palette.dark, isTrue);
  });

  test('支持 hex 与 rgba 颜色', () {
    expect(TitleBarPalette.parseCss('#001722')?.backgroundValue, 0x001722);
    expect(
      TitleBarPalette.parseCss('rgba(0, 23, 34, 1)')?.backgroundValue,
      0x001722,
    );
  });

  test('透明或非法颜色返回 null', () {
    expect(TitleBarPalette.parseCss('rgba(0, 0, 0, 0)'), isNull);
    expect(TitleBarPalette.parseCss('rgba(0, 0, 0, 0.5)'), isNull);
    expect(TitleBarPalette.parseCss(''), isNull);
    expect(TitleBarPalette.parseCss('transparent'), isNull);
  });
}
