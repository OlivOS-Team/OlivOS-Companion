import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/webui_language.dart';
import 'package:olivos_companion/models/app_language.dart';

void main() {
  test('webUiLanguageForLocale 将托盘界面语言映射为 WebUI 语言标签', () {
    expect(webUiLanguageForLocale(const Locale('zh', 'CN')), 'zh-CN');
    expect(webUiLanguageForLocale(const Locale('en')), 'en-US');
    expect(webUiLanguageForLocale(const Locale('ja')), 'ja');
  });

  test('webUiLanguageForSetting 遵循托盘语言设置而非系统语言', () {
    expect(
      webUiLanguageForSetting(AppLanguage.chinese, systemLocaleName: 'en_US'),
      'zh-CN',
    );
    expect(
      webUiLanguageForSetting(AppLanguage.english, systemLocaleName: 'zh_CN'),
      'en-US',
    );
    expect(
      webUiLanguageForSetting(AppLanguage.system, systemLocaleName: 'zh_CN'),
      'zh-CN',
    );
    expect(
      webUiLanguageForSetting(AppLanguage.system, systemLocaleName: 'en_US'),
      'en-US',
    );
    expect(
      webUiLanguageForSetting(AppLanguage.system, systemLocaleName: 'ja_JP'),
      'en-US',
    );
  });
}
