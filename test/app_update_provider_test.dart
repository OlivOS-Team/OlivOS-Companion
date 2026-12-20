import 'dart:convert';
import 'dart:ffi' show Abi;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/core/app_update_target.dart';
import 'package:olivos_companion/data/app_release_repository.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/about/app_version.dart';
import 'package:olivos_companion/models/app_update_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/state/app_update_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

class _MemorySettingsStore extends SettingsStore {
  AppUpdateSettings appUpdate = const AppUpdateSettings();
  NetworkSettings network = const NetworkSettings();
  LocalStorageSettings localStorage = const LocalStorageSettings();
  int appUpdateSaveCount = 0;

  @override
  Future<AppUpdateSettings> loadAppUpdateSettings() async => appUpdate;

  @override
  Future<void> saveAppUpdateSettings(AppUpdateSettings settings) async {
    appUpdate = settings;
    appUpdateSaveCount++;
  }

  @override
  Future<NetworkSettings> loadNetworkSettings() async => network;

  @override
  Future<LocalStorageSettings> loadLocalStorageSettings() async => localStorage;
}

Map<String, dynamic> _releaseJson({
  required String tag,
  required bool prerelease,
  List<Map<String, dynamic>> assets = const [],
}) {
  return <String, dynamic>{
    'tag_name': tag,
    'prerelease': prerelease,
    'draft': false,
    'name': 'Release $tag',
    'body': 'notes',
    'html_url':
        'https://github.com/OlivOS-Team/OlivOS-Companion/releases/tag/$tag',
    'published_at': '2026-12-21T00:00:00Z',
    'assets': assets,
  };
}

MockClient _client() {
  return MockClient((request) async {
    if (request.url.host == 'api.github.com' &&
        request.url.path == '/repos/OlivOS-Team/OlivOS-Companion/releases') {
      return http.Response(
        jsonEncode([
          _releaseJson(
            tag: 'v0.11.0-beta.1',
            prerelease: true,
            assets: [
              {
                'name': 'olivos-companion-0.11.0-beta.1-windows-setup-x64.exe',
                'size': 10,
                'digest': 'sha256:${'a' * 64}',
                'browser_download_url': 'https://github.com/OlivOS-Team/OlivOS-Companion/releases/download/v0.11.0-beta.1/olivos-companion-0.11.0-beta.1-windows-setup-x64.exe',
              },
            ],
          ),
          _releaseJson(
            tag: 'v0.10.0',
            prerelease: false,
            assets: [
              {
                'name': 'olivos-companion-0.10.0-windows-setup-x64.exe',
                'size': 10,
                'digest': 'sha256:${'b' * 64}',
                'browser_download_url': 'https://github.com/OlivOS-Team/OlivOS-Companion/releases/download/v0.10.0/olivos-companion-0.10.0-windows-setup-x64.exe',
              },
            ],
          ),
        ]),
        200,
      );
    }
    return http.Response('not found', 404);
  });
}

ProviderContainer _container({
  required _MemorySettingsStore store,
  required AppUpdateTarget target,
  String currentVersion = '0.9.0',
}) {
  final container = ProviderContainer(
    overrides: [
      settingsStoreProvider.overrideWithValue(store),
      appCurrentVersionProvider.overrideWith(
        (ref) async => AppVersion(version: currentVersion, buildNumber: '17'),
      ),
      appUpdateTargetProvider.overrideWithValue(target),
      appReleaseRepositoryProvider.overrideWithValue(
        AppReleaseRepository(client: _client(), target: target),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  const target = AppUpdateTarget(
    type: AppUpdateTargetType.windowsInstaller,
    abi: Abi.windowsX64,
  );

  test('check 默认正式版渠道，发现更高版本时标记 hasUpdate 并匹配资产', () async {
    final store = _MemorySettingsStore();
    final container = _container(store: store, target: target);

    await container.read(appUpdateProvider.notifier).check();

    final state = container.read(appUpdateProvider);
    expect(state.checking, isFalse);
    expect(state.checked, isTrue);
    expect(state.currentVersion, '0.9.0+17');
    expect(state.channel, AppUpdateChannel.stable);
    expect(state.latestRelease?.version, '0.10.0');
    expect(
      state.targetAsset?.name,
      'olivos-companion-0.10.0-windows-setup-x64.exe',
    );
    expect(state.hasUpdate, isTrue);
    expect(state.error, isNull);

    await container
        .read(appUpdateProvider.notifier)
        .setChannel(AppUpdateChannel.beta);
    final betaState = container.read(appUpdateProvider);
    expect(store.appUpdate.channel, AppUpdateChannel.beta);
    expect(store.appUpdateSaveCount, 1);
    expect(store.localStorage.sourceChannel, SourceChannel.stable);
    expect(betaState.channel, AppUpdateChannel.beta);
    expect(betaState.latestRelease?.version, '0.11.0-beta.1');
    expect(betaState.hasUpdate, isTrue);
  });

  test('当前版本已是最新或高于远端时不提示更新', () async {
    final store = _MemorySettingsStore();
    final container = _container(
      store: store,
      target: target,
      currentVersion: '0.10.0',
    );

    await container.read(appUpdateProvider.notifier).check();

    final state = container.read(appUpdateProvider);
    expect(state.latestRelease?.version, '0.10.0');
    expect(state.hasUpdate, isFalse);
  });

  test('启动自动检查设置默认开启且可独立持久化', () async {
    final store = _MemorySettingsStore();
    final container = _container(store: store, target: target);
    final settings = await container.read(appUpdateSettingsProvider.future);
    expect(settings.autoCheckOnStartup, isTrue);
    expect(settings.channel, AppUpdateChannel.stable);

    await container
        .read(appUpdateSettingsProvider.notifier)
        .save(settings.copyWith(autoCheckOnStartup: false));
    expect(store.appUpdate.autoCheckOnStartup, isFalse);
    expect(store.localStorage.sourceChannel, SourceChannel.stable);
  });

  test('查询失败记录错误且不标记更新', () async {
    final store = _MemorySettingsStore();
    final container = ProviderContainer(
      overrides: [
        settingsStoreProvider.overrideWithValue(store),
        appCurrentVersionProvider.overrideWith(
          (ref) async => const AppVersion(version: '0.9.0', buildNumber: '17'),
        ),
        appUpdateTargetProvider.overrideWithValue(target),
        appReleaseRepositoryProvider.overrideWithValue(
          AppReleaseRepository(
            client: MockClient((_) async => http.Response('error', 500)),
            target: target,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(appUpdateProvider.notifier).check(silent: true);
    final state = container.read(appUpdateProvider);
    expect(state.checked, isTrue);
    expect(state.hasUpdate, isFalse);
    expect(state.error, isNotNull);
  });
}
