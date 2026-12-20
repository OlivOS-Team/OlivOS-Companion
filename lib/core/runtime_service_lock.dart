import 'dart:async';

import 'package:flutter/services.dart';

/// Acquires the process-wide single-instance lock for the desktop local
/// runtime service. The native runner holds the lock until process exit.
class RuntimeServiceLock {
  static const _channel = MethodChannel('olivos_companion/window');

  static Future<bool> acquire() async {
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        final result = await _channel.invokeMethod<bool>(
          'acquireRuntimeServiceLock',
        );
        return result ?? false;
      } on MissingPluginException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } catch (_) {
        return false;
      }
    }
    return false;
  }
}
