import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform_capabilities.dart';
import '../models/keep_alive_state.dart';

/// Android background keep-alive bridge used by the settings dialog.
abstract class KeepAliveService {
  Future<KeepAliveState> getState();

  Future<bool> openItem(String id);

  Future<bool> requestNotificationPermission();

  Future<bool> takePendingOpenKeepAlive();

  void setOpenHandler(void Function()? handler);
}

class AndroidKeepAliveService implements KeepAliveService {
  AndroidKeepAliveService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('olivos_companion/keep_alive') {
    _channel.setMethodCallHandler(_handleCall);
  }

  final MethodChannel _channel;
  void Function()? _openHandler;

  Future<Object?> _handleCall(MethodCall call) async {
    if (call.method == 'openKeepAliveSettings') {
      _openHandler?.call();
      return null;
    }
    throw MissingPluginException('Unknown keep-alive method: ${call.method}');
  }

  @override
  Future<KeepAliveState> getState() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>('getState');
    if (raw == null) {
      throw PlatformException(
        code: 'invalid_state',
        message: 'Keep-alive state is unavailable',
      );
    }
    return KeepAliveState.fromMap(raw);
  }

  @override
  Future<bool> openItem(String id) async {
    final result = await _channel.invokeMethod<bool>('openItem', {'id': id});
    return result ?? false;
  }

  @override
  Future<bool> requestNotificationPermission() async {
    final result = await _channel.invokeMethod<bool>(
      'requestNotificationPermission',
    );
    return result ?? false;
  }

  @override
  Future<bool> takePendingOpenKeepAlive() async {
    final result = await _channel.invokeMethod<bool>(
      'takePendingOpenKeepAlive',
    );
    return result ?? false;
  }

  @override
  void setOpenHandler(void Function()? handler) {
    _openHandler = handler;
  }
}

/// Whether the background keep-alive UI is exposed (Android full build only).
final keepAliveSupportedProvider = Provider<bool>(
  (ref) => usesAndroidLocalRuntime,
);

final keepAliveServiceProvider = Provider<KeepAliveService>(
  (ref) => AndroidKeepAliveService(),
);

/// Becomes true after the launch splash animation has finished.
final launchAnimationCompletedProvider = Provider<ValueNotifier<bool>>((ref) {
  final notifier = ValueNotifier<bool>(
    ref.read(initialLaunchAnimationCompletedProvider),
  );
  ref.onDispose(notifier.dispose);
  return notifier;
});

/// Test hook: allows launching the page with the splash already finished.
final initialLaunchAnimationCompletedProvider = Provider<bool>((ref) => false);

/// Delay between launch completion and the automatic keep-alive prompt.
final keepAlivePromptDelayProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 1),
);
