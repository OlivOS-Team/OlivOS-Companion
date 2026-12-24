import 'dart:io';

import 'package:flutter/widgets.dart';

import '../models/app_language.dart';

/// Converts an effective application [locale] to the language tag used by
/// OlivOS WebUI and local instance configuration.
///
/// Unknown languages are returned as-is; the WebUI injection falls back to
/// English when the frontend does not support the language.
String webUiLanguageForLocale(Locale locale) {
  return switch (locale.languageCode) {
    'zh' => 'zh-CN',
    'en' => 'en-US',
    _ => locale.toLanguageTag(),
  };
}

/// Resolves the OlivOS language tag for the tray [setting].
///
/// [systemLocaleName] is only consulted for [AppLanguage.system].
String webUiLanguageForSetting(
  AppLanguage setting, {
  String? systemLocaleName,
}) {
  return switch (setting) {
    AppLanguage.chinese => 'zh-CN',
    AppLanguage.english => 'en-US',
    AppLanguage.system =>
      (systemLocaleName ?? Platform.localeName).toLowerCase().startsWith('zh')
          ? 'zh-CN'
          : 'en-US',
  };
}
