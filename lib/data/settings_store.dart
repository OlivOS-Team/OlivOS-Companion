import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import '../models/app_language.dart';
import '../models/app_update_settings.dart';
import '../models/general_settings.dart';
import '../models/keep_alive_settings.dart';
import '../models/local_storage_settings.dart';
import '../models/network_settings.dart';

class SettingsStore {
  SettingsStore({this.dataDirectory});

  static const _fileName = 'settings.json';
  static const _themeModeKey = 'themeMode';
  static const _languageKey = 'language';
  static const _generalKey = 'general';
  static const _localStorageKey = 'localStorage';
  static const _networkKey = 'network';
  static const _appUpdateKey = 'appUpdate';
  static const _keepAliveKey = 'keepAlive';

  final Directory? dataDirectory;

  Future<File> _settingsFile() async {
    final directory = dataDirectory ?? await AppPaths.dataDirectory();
    return File(p.join(directory.path, _fileName));
  }

  Future<Map<String, dynamic>> _readSettings() async {
    try {
      final file = await _settingsFile();
      if (!await file.exists()) return {};
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, dynamic>
          ? Map<String, dynamic>.from(decoded)
          : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeSetting(String key, String value) =>
      _writeRawSetting(key, value);

  Future<void> _writeRawSetting(String key, Object? value) async {
    final file = await _settingsFile();
    final settings = await _readSettings();
    settings[key] = value;
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(settings), flush: true);
  }

  Future<ThemeMode> loadThemeMode() async {
    final settings = await _readSettings();
    return switch (settings[_themeModeKey]) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> saveThemeMode(ThemeMode mode) =>
      _writeSetting(_themeModeKey, mode.name);

  Future<AppLanguage> loadAppLanguage() async {
    final settings = await _readSettings();
    final raw = settings[_languageKey];
    if (raw is String) {
      for (final language in AppLanguage.values) {
        if (language.name == raw) return language;
      }
    }
    return AppLanguage.system;
  }

  Future<void> saveAppLanguage(AppLanguage language) =>
      _writeSetting(_languageKey, language.name);

  Future<GeneralSettings> loadGeneralSettings() async {
    final settings = await _readSettings();
    final raw = settings[_generalKey];
    if (raw is Map) {
      return GeneralSettings.fromJson(Map<String, dynamic>.from(raw));
    }
    // Migrate the launch-at-startup preference previously stored together
    // with local instance settings.
    final legacy = settings[_localStorageKey];
    if (legacy is Map && legacy['launchAtStartup'] is bool) {
      return GeneralSettings(
        launchAtStartup: legacy['launchAtStartup'] as bool,
      );
    }
    return const GeneralSettings();
  }

  Future<void> saveGeneralSettings(GeneralSettings settings) =>
      _writeRawSetting(_generalKey, settings.toJson());

  Future<LocalStorageSettings> loadLocalStorageSettings() async {
    final settings = await _readSettings();
    final raw = settings[_localStorageKey];
    if (raw is Map) {
      return LocalStorageSettings.fromJson(Map<String, dynamic>.from(raw));
    }
    return const LocalStorageSettings();
  }

  Future<void> saveLocalStorageSettings(LocalStorageSettings settings) async {
    final file = await _settingsFile();
    final data = await _readSettings();
    if (data[_generalKey] is! Map) {
      final legacy = data[_localStorageKey];
      if (legacy is Map && legacy['launchAtStartup'] is bool) {
        data[_generalKey] = GeneralSettings(
          launchAtStartup: legacy['launchAtStartup'] as bool,
        ).toJson();
      }
    }
    data[_localStorageKey] = settings.toJson();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(data), flush: true);
  }

  Future<NetworkSettings> loadNetworkSettings() async {
    final settings = await _readSettings();
    final raw = settings[_networkKey];
    if (raw is Map) {
      return NetworkSettings.fromJson(Map<String, dynamic>.from(raw));
    }
    return const NetworkSettings();
  }

  Future<void> saveNetworkSettings(NetworkSettings settings) =>
      _writeRawSetting(_networkKey, settings.toJson());

  Future<AppUpdateSettings> loadAppUpdateSettings() async {
    final settings = await _readSettings();
    final raw = settings[_appUpdateKey];
    if (raw is Map) {
      return AppUpdateSettings.fromJson(Map<String, dynamic>.from(raw));
    }
    return const AppUpdateSettings();
  }

  Future<void> saveAppUpdateSettings(AppUpdateSettings settings) =>
      _writeRawSetting(_appUpdateKey, settings.toJson());

  Future<KeepAliveSettings> loadKeepAliveSettings() async {
    final settings = await _readSettings();
    final raw = settings[_keepAliveKey];
    if (raw is Map) {
      return KeepAliveSettings.fromJson(Map<String, dynamic>.from(raw));
    }
    return const KeepAliveSettings();
  }

  Future<void> saveKeepAliveDontAsk(bool dontAsk) async {
    final settings = await _readSettings();
    final raw = settings[_keepAliveKey];
    final data = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    data['dontAsk'] = dontAsk;
    await _writeRawSetting(_keepAliveKey, data);
  }
}
