import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/local_storage_settings.dart';
import '../models/network_settings.dart';
import 'theme_mode_provider.dart';

final localStorageSettingsProvider =
    AsyncNotifierProvider<LocalStorageSettingsNotifier, LocalStorageSettings>(
      LocalStorageSettingsNotifier.new,
    );

class LocalStorageSettingsNotifier extends AsyncNotifier<LocalStorageSettings> {
  @override
  Future<LocalStorageSettings> build() {
    return ref.read(settingsStoreProvider).loadLocalStorageSettings();
  }

  Future<void> save(LocalStorageSettings settings) async {
    await ref.read(settingsStoreProvider).saveLocalStorageSettings(settings);
    state = AsyncData(settings);
  }
}

final networkSettingsProvider =
    AsyncNotifierProvider<NetworkSettingsNotifier, NetworkSettings>(
      NetworkSettingsNotifier.new,
    );

class NetworkSettingsNotifier extends AsyncNotifier<NetworkSettings> {
  @override
  Future<NetworkSettings> build() {
    return ref.read(settingsStoreProvider).loadNetworkSettings();
  }

  Future<void> save(NetworkSettings settings) async {
    await ref.read(settingsStoreProvider).saveNetworkSettings(settings);
    state = AsyncData(settings);
  }
}
