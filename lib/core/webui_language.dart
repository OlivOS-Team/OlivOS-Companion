import 'dart:io';

import 'package:flutter/widgets.dart';

import '../models/app_language.dart';

/// Converts an effective application [locale] to the language tag used by
/// OlivOS WebUI and local instance configuration.
///
/// OlivOS and its WebUI currently ship `zh-CN` and `en-US` only, so every
/// other tray language falls back to English.
String webUiLanguageForLocale(Locale locale) {
  return switch (locale.languageCode) {
    'zh' => 'zh-CN',
    'en' => 'en-US',
    _ => 'en-US',
  };
}

/// Resolves the OlivOS language tag for the tray [setting].
///
/// [systemLocaleName] is only consulted for [AppLanguage.system]. OlivOS and
/// its WebUI currently ship `zh-CN` and `en-US` only, so other tray languages
/// fall back to English.
String webUiLanguageForSetting(
  AppLanguage setting, {
  String? systemLocaleName,
}) {
  return switch (setting) {
    AppLanguage.chinese => 'zh-CN',
    AppLanguage.system =>
      (systemLocaleName ?? Platform.localeName).toLowerCase().startsWith('zh')
          ? 'zh-CN'
          : 'en-US',
    _ => 'en-US',
  };
}
