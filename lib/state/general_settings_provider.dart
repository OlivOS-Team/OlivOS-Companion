import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/autostart_service.dart';
import '../models/general_settings.dart';
import 'theme_mode_provider.dart';

typedef AutostartSetter = Future<void> Function(bool enabled);

final autostartSetterProvider = Provider<AutostartSetter>(
  (ref) => AutostartService.setEnabled,
);

final generalSettingsProvider =
    AsyncNotifierProvider<GeneralSettingsNotifier, GeneralSettings>(
      GeneralSettingsNotifier.new,
    );

class GeneralSettingsNotifier extends AsyncNotifier<GeneralSettings> {
  @override
  Future<GeneralSettings> build() {
    return ref.read(settingsStoreProvider).loadGeneralSettings();
  }

  Future<void> save(GeneralSettings settings) async {
    await ref.read(settingsStoreProvider).saveGeneralSettings(settings);
    state = AsyncData(settings);
  }
}
