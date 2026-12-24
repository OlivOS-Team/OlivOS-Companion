import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/models/app_language.dart';
import 'package:olivos_companion/models/app_update_settings.dart';
import 'package:olivos_companion/models/general_settings.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

void main() {
  test('默认主题为跟随系统', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    expect(await store.loadThemeMode(), ThemeMode.system);
  });

  test('默认语言为跟随系统', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    expect(await store.loadAppLanguage(), AppLanguage.system);
  });

  test('主题设置可持久化', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    await store.saveThemeMode(ThemeMode.dark);
    expect(await store.loadThemeMode(), ThemeMode.dark);

    await store.saveThemeMode(ThemeMode.light);
    expect(await store.loadThemeMode(), ThemeMode.light);
  });

  test('语言设置可持久化且不覆盖主题设置', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    await store.saveThemeMode(ThemeMode.dark);
    await store.saveAppLanguage(AppLanguage.english);

    expect(await store.loadAppLanguage(), AppLanguage.english);
    expect(await store.loadThemeMode(), ThemeMode.dark);

    await store.saveAppLanguage(AppLanguage.chinese);
    expect(await store.loadAppLanguage(), AppLanguage.chinese);

    await store.saveAppLanguage(AppLanguage.japanese);
    expect(await store.loadAppLanguage(), AppLanguage.japanese);

    await store.saveAppLanguage(AppLanguage.esperanto);
    expect(await store.loadAppLanguage(), AppLanguage.esperanto);
    expect(await store.loadThemeMode(), ThemeMode.dark);
  });

  test('通用设置可持久化并迁移旧版开机自启动设置', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    final defaults = await store.loadGeneralSettings();
    expect(defaults.launchAtStartup, isFalse);
    expect(defaults.showInstanceAddress, isFalse);
    expect(defaults.askOnLastWindowClose, isTrue);
    expect(
      defaults.closeLastWindowAction,
      CloseLastWindowAction.minimizeToTray,
    );

    await File(p.join(directory.path, 'settings.json')).writeAsString(
      jsonEncode({
        'localStorage': {'launchAtStartup': true},
      }),
    );
    final migrated = await store.loadGeneralSettings();
    expect(migrated.launchAtStartup, isTrue);
    expect(migrated.showInstanceAddress, isFalse);
    expect(migrated.askOnLastWindowClose, isTrue);
    expect(
      migrated.closeLastWindowAction,
      CloseLastWindowAction.minimizeToTray,
    );

    await store.saveThemeMode(ThemeMode.dark);
    await store.saveGeneralSettings(
      const GeneralSettings(
        launchAtStartup: false,
        showInstanceAddress: true,
        askOnLastWindowClose: false,
        closeLastWindowAction: CloseLastWindowAction.exit,
      ),
    );
    final saved = await store.loadGeneralSettings();
    expect(saved.launchAtStartup, isFalse);
    expect(saved.showInstanceAddress, isTrue);
    expect(saved.askOnLastWindowClose, isFalse);
    expect(saved.closeLastWindowAction, CloseLastWindowAction.exit);
    expect(await store.loadThemeMode(), ThemeMode.dark);

    await File(p.join(directory.path, 'settings.json')).writeAsString(
      jsonEncode({
        'localStorage': {'launchAtStartup': true},
      }),
    );
    final legacyStore = SettingsStore(dataDirectory: directory);
    await legacyStore.saveLocalStorageSettings(
      const LocalStorageSettings(sourcesDir: r'D:\OlivOS\sources'),
    );
    expect((await legacyStore.loadGeneralSettings()).launchAtStartup, isTrue);
  });

  test('本地实例目录设置可持久化且不影响主题和语言', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    await store.saveThemeMode(ThemeMode.dark);
    await store.saveAppLanguage(AppLanguage.english);

    expect(await store.loadLocalStorageSettings(), isA<LocalStorageSettings>());
    expect((await store.loadLocalStorageSettings()).hasOverrides, isFalse);

    await store.saveLocalStorageSettings(
      const LocalStorageSettings(
        sourcesDir: r'D:\OlivOS\src',
        instancesDir: r'E:\OlivOS\instances',
        runtimeDir: '  ',
        cacheDir: r'D:\OlivOS\cache',
      ),
    );

    final loaded = await store.loadLocalStorageSettings();
    expect(loaded.sourcesDir, r'D:\OlivOS\src');
    expect(loaded.instancesDir, r'E:\OlivOS\instances');
    expect(loaded.runtimeDir, isNull);
    expect(loaded.cacheDir, r'D:\OlivOS\cache');
    expect(loaded.hasOverrides, isTrue);
    expect(await store.loadThemeMode(), ThemeMode.dark);
    expect(await store.loadAppLanguage(), AppLanguage.english);
  });

  test('网络设置可持久化且不影响其它设置', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    await store.saveThemeMode(ThemeMode.light);

    expect((await store.loadNetworkSettings()).proxyMode, ProxyMode.system);

    await store.saveNetworkSettings(
      const NetworkSettings(
        proxyMode: ProxyMode.manual,
        proxyUrl: 'http://127.0.0.1:7890',
        downloadSourceId: 'gh-proxy-com',
      ),
    );

    final network = await store.loadNetworkSettings();
    expect(network.proxyMode, ProxyMode.manual);
    expect(network.proxyUrl, 'http://127.0.0.1:7890');
    expect(network.downloadSourceId, 'gh-proxy-com');
    expect(await store.loadThemeMode(), ThemeMode.light);
  });

  test('应用更新设置独立持久化且与本地实例更新渠道互不影响', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));
    final store = SettingsStore(dataDirectory: directory);

    final defaults = await store.loadAppUpdateSettings();
    expect(defaults.autoCheckOnStartup, isTrue);
    expect(defaults.channel, AppUpdateChannel.stable);

    await store.saveLocalStorageSettings(
      const LocalStorageSettings(sourceChannel: SourceChannel.stable),
    );
    await store.saveAppUpdateSettings(
      const AppUpdateSettings(
        autoCheckOnStartup: false,
        channel: AppUpdateChannel.beta,
      ),
    );
    final loaded = await store.loadAppUpdateSettings();
    expect(loaded.autoCheckOnStartup, isFalse);
    expect(loaded.channel, AppUpdateChannel.beta);
    expect(
      (await store.loadLocalStorageSettings()).sourceChannel,
      SourceChannel.stable,
    );

    await store.saveLocalStorageSettings(
      const LocalStorageSettings(sourceChannel: SourceChannel.beta),
    );
    expect(
      (await store.loadAppUpdateSettings()).channel,
      AppUpdateChannel.beta,
    );
    await store.saveAppUpdateSettings(
      const AppUpdateSettings(
        autoCheckOnStartup: true,
        channel: AppUpdateChannel.stable,
      ),
    );
    expect(
      (await store.loadLocalStorageSettings()).sourceChannel,
      SourceChannel.beta,
    );
  });
}
