import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_update_installer.dart';
import '../core/app_update_target.dart';
import '../core/semantic_version.dart';
import '../data/app_release_repository.dart';
import '../features/about/app_version.dart';
import '../models/app_update_settings.dart';
import '../models/network_settings.dart';
import 'theme_mode_provider.dart';

final appCurrentVersionProvider = FutureProvider<AppVersion>(
  (ref) => loadAppVersion(),
);

final appUpdateTargetProvider = Provider<AppUpdateTarget>(
  (ref) => detectAppUpdateTarget(),
);

final appUpdateInstallerProvider = Provider<AppUpdateInstaller>(
  (ref) => const AppUpdateInstaller(),
);

final appReleaseRepositoryProvider = Provider<AppReleaseRepository>(
  (ref) => AppReleaseRepository(target: ref.watch(appUpdateTargetProvider)),
);

final appUpdateSettingsProvider =
    AsyncNotifierProvider<AppUpdateSettingsNotifier, AppUpdateSettings>(
      AppUpdateSettingsNotifier.new,
    );

class AppUpdateSettingsNotifier extends AsyncNotifier<AppUpdateSettings> {
  @override
  Future<AppUpdateSettings> build() {
    return ref.read(settingsStoreProvider).loadAppUpdateSettings();
  }

  Future<void> save(AppUpdateSettings settings) async {
    await ref.read(settingsStoreProvider).saveAppUpdateSettings(settings);
    state = AsyncData(settings);
  }
}

class AppUpdateState {
  const AppUpdateState({
    this.checking = false,
    this.checked = false,
    this.currentVersion,
    this.channel = AppUpdateChannel.stable,
    this.latestRelease,
    this.targetAsset,
    this.hasUpdate = false,
    this.error,
  });

  final bool checking;
  final bool checked;
  final String? currentVersion;
  final AppUpdateChannel channel;
  final AppReleaseInfo? latestRelease;
  final AppReleaseAsset? targetAsset;
  final bool hasUpdate;
  final String? error;
}

final appUpdateProvider = NotifierProvider<AppUpdateNotifier, AppUpdateState>(
  AppUpdateNotifier.new,
);

class AppUpdateNotifier extends Notifier<AppUpdateState> {
  @override
  AppUpdateState build() => const AppUpdateState();

  Future<void> check({
    bool silent = false,
    AppUpdateChannel? channelOverride,
  }) async {
    if (state.checking) return;
    AppUpdateSettings settings;
    try {
      settings = await ref.read(appUpdateSettingsProvider.future);
    } catch (_) {
      settings = const AppUpdateSettings();
    }
    final channel = channelOverride ?? settings.channel;
    if (!ref.mounted) return;
    state = AppUpdateState(
      checking: true,
      checked: state.checked,
      currentVersion: state.currentVersion,
      channel: channel,
      latestRelease: state.latestRelease,
      targetAsset: state.targetAsset,
      hasUpdate: state.hasUpdate,
    );

    String? currentDisplay;
    AppReleaseInfo? release;
    AppReleaseAsset? asset;
    var hasUpdate = false;
    String? error;
    try {
      final appVersion = await ref.read(appCurrentVersionProvider.future);
      currentDisplay = appVersion.fullVersion;
      final currentSemantic =
          SemanticVersion.tryParse(appVersion.version) ??
          SemanticVersion.tryParse(appVersion.fullVersion);
      final NetworkSettings network = await ref
          .read(settingsStoreProvider)
          .loadNetworkSettings();
      final repository = ref.read(appReleaseRepositoryProvider);
      release = await repository.fetchLatestRelease(
        channel: channel,
        network: network,
      );
      if (release != null) {
        asset = repository.matchTargetAsset(release);
        hasUpdate =
            currentSemantic != null &&
            release.semanticVersion.compareTo(currentSemantic) > 0;
      }
    } catch (failure) {
      error = failure is AppUpdateException ? failure.message : '$failure';
    }
    if (!ref.mounted) return;
    state = AppUpdateState(
      checking: false,
      checked: true,
      currentVersion: currentDisplay ?? state.currentVersion,
      channel: channel,
      latestRelease: release,
      targetAsset: asset,
      hasUpdate: hasUpdate,
      error: error,
    );
  }

  Future<void> refresh() => check();

  Future<void> ensureChecked() async {
    if (state.checked || state.checking) return;
    await check();
  }

  Future<void> setChannel(AppUpdateChannel channel) async {
    if (state.checking) return;
    try {
      final settings = await ref.read(appUpdateSettingsProvider.future);
      await ref
          .read(appUpdateSettingsProvider.notifier)
          .save(settings.copyWith(channel: channel));
    } catch (_) {
      // Still re-check with the requested channel even if saving fails.
    }
    if (!ref.mounted) return;
    await check(channelOverride: channel);
  }
}
