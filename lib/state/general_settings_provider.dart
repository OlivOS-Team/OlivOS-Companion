import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/autostart_service.dart';

typedef AutostartSetter = Future<void> Function(bool enabled);

final autostartSetterProvider = Provider<AutostartSetter>(
  (ref) => AutostartService.setEnabled,
);
