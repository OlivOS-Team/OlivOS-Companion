import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_webui_config.dart';

/// Reads and writes each local instance's `conf/config.json` WebUI endpoint.
final localWebUiConfigStoreProvider = Provider<LocalWebUiConfigStore>(
  (ref) => const LocalWebUiConfigStore(),
);
