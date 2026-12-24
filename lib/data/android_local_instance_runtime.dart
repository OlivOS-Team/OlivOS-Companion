import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../models/instance_profile.dart';
import '../models/network_settings.dart';
import 'local_instance_runtime.dart';
import 'local_operation_cancellation.dart';
import 'local_webui_auth.dart';

/// Android runtime backed by the Chaquopy-powered `:olivos` foreground service.
class AndroidLocalInstanceRuntime implements LocalInstanceRuntimeContract {
  AndroidLocalInstanceRuntime({
    InstanceHealthChecker? healthChecker,
    this.readyTimeout = const Duration(seconds: 120),
    this.pollInterval = const Duration(milliseconds: 500),
    this.monitorInterval = const Duration(seconds: 5),
    this.failureThreshold = 2,
    bool Function()? isAppForeground,
  }) : _healthChecker = healthChecker ?? HttpInstanceHealthChecker(),
       _isAppForeground = isAppForeground ?? _defaultIsForeground;

  static const _channel = MethodChannel('olivos_companion/local_runtime');

  static bool _defaultIsForeground() {
    try {
      final state = WidgetsBinding.instance.lifecycleState;
      return state == null || state == AppLifecycleState.resumed;
    } catch (_) {
      return true;
    }
  }

  final InstanceHealthChecker _healthChecker;
  final bool Function() _isAppForeground;
  final Duration readyTimeout;
  final Duration pollInterval;
  final Duration monitorInterval;
  final int failureThreshold;

  final Map<String, LocalInstanceState> _states = {};
  final Map<String, Timer> _monitorTimers = {};
  final Map<String, int> _healthFailures = {};
  final Map<String, String> _baseUrls = {};
  final Map<String, LocalOperationCancellation> _startCancellations = {};
  final Map<String, Future<void>> _startFutures = {};
  final StreamController<Map<String, LocalInstanceState>> _stateController =
      StreamController<Map<String, LocalInstanceState>>.broadcast();

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream =>
      _stateController.stream;

  @override
  LocalInstanceState stateOf(String instanceId) =>
      _states[instanceId] ?? LocalInstanceState.stopped;

  void _setState(String instanceId, LocalInstanceState state) {
    _states[instanceId] = state;
    if (!_stateController.isClosed) {
      _stateController.add(
        Map<String, LocalInstanceState>.unmodifiable(_states),
      );
    }
  }

  @override
  void markPreparing(String instanceId) {
    if (_states[instanceId]?.isRunning == true) return;
    if (_startCancellations.containsKey(instanceId)) return;
    _setState(
      instanceId,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.preparing,
        message: 'Preparing configuration',
      ),
    );
  }

  @override
  void markWaiting(String instanceId) {
    if (_states[instanceId]?.isRunning == true) return;
    if (_startCancellations.containsKey(instanceId)) return;
    _setState(
      instanceId,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.waiting,
        message: 'Waiting to start',
      ),
    );
  }

  Future<void> _stopNativeBestEffort(String instanceId) async {
    try {
      await _channel.invokeMethod<bool>('stopInstance', {
        'instanceId': instanceId,
      });
    } catch (_) {
      // Service may already be gone.
    }
  }

  @override
  Future<void> start({
    required InstanceProfile profile,
    required String pythonExecutable,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String password,
    String? language,
    LocalOperationCancellation? cancellation,
  }) async {
    final config = profile.local;
    if (config == null) {
      throw LocalInstanceException('实例缺少本地配置');
    }
    if (config.isRelease) {
      throw const LocalInstanceException('Android 完整版仅支持源码方式运行本地实例');
    }
    for (final entry in _states.entries) {
      if (entry.key != profile.id &&
          (entry.value.isRunning || entry.value.isTransitioning)) {
        throw const LocalInstanceException('Android 完整版同一时间仅支持运行一个本地实例');
      }
    }
    final baseUrl = profile.baseUrl;
    final activeCancellation = cancellation ?? LocalOperationCancellation();
    final startDone = Completer<void>();
    _startCancellations[profile.id] = activeCancellation;
    _startFutures[profile.id] = startDone.future;
    try {
      activeCancellation.throwIfCancelled();
      _setState(
        profile.id,
        const LocalInstanceState(
          status: LocalInstanceStateStatus.starting,
          message: 'Starting OlivOS',
        ),
      );
      await LocalWebUiAuth.ensureAuthFile(
        path: LocalInstancePaths(config).authPath,
        password: password,
      );
      activeCancellation.throwIfCancelled();
      await _channel.invokeMethod<bool>('startInstance', {
        'instanceId': profile.id,
        'sourceDir': config.sourceDir,
        'instanceDir': config.instanceDir,
        'port': config.port,
        'password': password,
        'language': language ?? '',
      });
      activeCancellation.throwIfCancelled();
      _baseUrls[profile.id] = baseUrl;
      final deadline = DateTime.now().add(readyTimeout);
      var ready = false;
      while (DateTime.now().isBefore(deadline)) {
        activeCancellation.throwIfCancelled();
        ready = await Future.any<bool>([
          _healthChecker.isReady(
            baseUrl: baseUrl,
            timeout: const Duration(seconds: 3),
          ),
          activeCancellation.whenCancelled.then<bool>((_) => false),
        ]);
        activeCancellation.throwIfCancelled();
        if (ready) break;
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) break;
        final wait = remaining < pollInterval ? remaining : pollInterval;
        await Future.any<void>([
          Future<void>.delayed(wait),
          activeCancellation.whenCancelled,
        ]);
        activeCancellation.throwIfCancelled();
      }
      activeCancellation.throwIfCancelled();
      if (!ready) {
        _baseUrls.remove(profile.id);
        await _stopNativeBestEffort(profile.id);
        _setState(
          profile.id,
          const LocalInstanceState(
            status: LocalInstanceStateStatus.error,
            error: 'Timed out waiting for OlivOS WebUI',
          ),
        );
        throw const LocalInstanceException(
          'Timed out waiting for OlivOS WebUI',
        );
      }
      _setState(
        profile.id,
        LocalInstanceState(
          status: LocalInstanceStateStatus.running,
          startedAt: DateTime.now(),
        ),
      );
      _startHealthMonitor(profile.id, baseUrl);
    } on LocalInstanceCancelledException {
      _stopHealthMonitor(profile.id);
      _baseUrls.remove(profile.id);
      await _stopNativeBestEffort(profile.id);
      _setState(profile.id, LocalInstanceState.stopped);
      rethrow;
    } on LocalInstanceException {
      rethrow;
    } on PlatformException catch (error) {
      final message = error.code == 'already_running'
          ? 'Android 完整版同一时间仅支持运行一个本地实例'
          : 'Failed to start Android instance: $error';
      _setState(
        profile.id,
        LocalInstanceState(
          status: LocalInstanceStateStatus.error,
          error: message,
        ),
      );
      throw LocalInstanceException(message);
    } catch (error) {
      _setState(
        profile.id,
        LocalInstanceState(
          status: LocalInstanceStateStatus.error,
          error: '$error',
        ),
      );
      throw LocalInstanceException('Failed to start Android instance: $error');
    } finally {
      if (identical(_startCancellations[profile.id], activeCancellation)) {
        _startCancellations.remove(profile.id);
        _startFutures.remove(profile.id);
      }
      if (!startDone.isCompleted) startDone.complete();
    }
  }

  @override
  Future<void> restoreRunningInstance() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getRunningInstance',
      );
      if (raw == null) return;
      final instanceId = raw['instanceId'];
      final port = raw['port'];
      if (instanceId is! String || instanceId.isEmpty || port is! int) return;
      final baseUrl = 'http://127.0.0.1:$port';
      _baseUrls[instanceId] = baseUrl;
      if (_states[instanceId]?.isRunning == true) return;
      _setState(
        instanceId,
        LocalInstanceState(
          status: LocalInstanceStateStatus.running,
          startedAt: DateTime.now(),
        ),
      );
      _startHealthMonitor(instanceId, baseUrl);
    } catch (_) {
      // Recovery is best-effort; startup flow continues with empty state.
    }
  }

  @override
  Future<void> resetWebUiPassword({
    required InstanceProfile profile,
    required String password,
  }) async {
    final config = profile.local;
    if (config == null) {
      throw const LocalInstanceException('实例缺少本地配置');
    }
    if (config.isRelease) {
      throw const LocalInstanceException('Android 完整版仅支持源码方式运行本地实例');
    }
    if (password.isEmpty) {
      throw const LocalInstanceException('密码不能为空');
    }
    try {
      await LocalWebUiAuth.ensureAuthFile(
        path: LocalInstancePaths(config).authPath,
        password: password,
        force: true,
      );
    } catch (error) {
      throw LocalInstanceException('重置本地实例登录凭证失败：$error');
    }
  }

  void _startHealthMonitor(String instanceId, String baseUrl) {
    _monitorTimers.remove(instanceId)?.cancel();
    _healthFailures[instanceId] = 0;
    _monitorTimers[instanceId] = Timer.periodic(monitorInterval, (timer) async {
      if (_states[instanceId]?.isRunning != true) {
        timer.cancel();
        return;
      }
      final healthy = await _healthChecker.isReady(
        baseUrl: baseUrl,
        timeout: const Duration(seconds: 3),
      );
      if (_states[instanceId]?.isRunning != true) return;
      if (healthy) {
        _healthFailures[instanceId] = 0;
        return;
      }
      if (!_isAppForeground()) return;
      final failures = (_healthFailures[instanceId] ?? 0) + 1;
      _healthFailures[instanceId] = failures;
      if (failures < failureThreshold) return;
      timer.cancel();
      _monitorTimers.remove(instanceId);
      try {
        await _channel.invokeMethod<bool>('stopInstance', {
          'instanceId': instanceId,
        });
      } catch (_) {
        // Service may already be gone.
      }
      if (_states[instanceId]?.isRunning == true) {
        _baseUrls.remove(instanceId);
        _setState(
          instanceId,
          const LocalInstanceState(
            status: LocalInstanceStateStatus.error,
            error: 'OlivOS stopped running',
          ),
        );
      }
    });
  }

  void _stopHealthMonitor(String instanceId) {
    _monitorTimers.remove(instanceId)?.cancel();
    _healthFailures.remove(instanceId);
  }

  @override
  Future<void> stop(String instanceId) async {
    final activeCancellation = _startCancellations[instanceId];
    final activeFuture = _startFutures[instanceId];
    if (activeCancellation != null) {
      activeCancellation.cancel();
      if (activeFuture != null) {
        try {
          await activeFuture;
        } catch (_) {
          // Startup cancellation already stopped the native instance.
        }
      }
      if (_states[instanceId]?.status == LocalInstanceStateStatus.stopped) {
        _baseUrls.remove(instanceId);
        return;
      }
    }
    final previous = _states[instanceId] ?? LocalInstanceState.stopped;
    final baseUrl = _baseUrls[instanceId];
    _stopHealthMonitor(instanceId);
    _setState(
      instanceId,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.stopping,
        message: 'Stopping OlivOS',
      ),
    );
    try {
      final stopped = await _channel.invokeMethod<bool>('stopInstance', {
        'instanceId': instanceId,
      });
      if (stopped != true) {
        throw const LocalInstanceException('停止本地实例失败');
      }
    } catch (error) {
      if (previous.isRunning && baseUrl != null) {
        _setState(instanceId, previous);
        _startHealthMonitor(instanceId, baseUrl);
      } else if (previous.status != LocalInstanceStateStatus.stopped) {
        _setState(instanceId, previous);
      } else {
        _setState(
          instanceId,
          LocalInstanceState(
            status: LocalInstanceStateStatus.error,
            error: '$error',
          ),
        );
      }
      if (error is LocalInstanceException) rethrow;
      throw LocalInstanceException('Failed to stop Android instance: $error');
    }
    _baseUrls.remove(instanceId);
    _setState(instanceId, LocalInstanceState.stopped);
  }

  @override
  Future<void> stopAll() async {
    final active = <String>{
      ..._states.entries
          .where(
            (entry) => entry.value.isRunning || entry.value.isTransitioning,
          )
          .map((entry) => entry.key),
      ..._startCancellations.keys,
    }.toList();
    if (active.isEmpty) {
      try {
        await _channel.invokeMethod<bool>(
          'stopInstance',
          const <String, Object?>{},
        );
      } catch (_) {
        // Nothing to clean up.
      }
      return;
    }
    for (final id in active) {
      try {
        await stop(id);
      } catch (_) {
        // Continue cleaning up remaining instances.
      }
    }
  }

  @override
  Future<void> dispose() async {
    for (final timer in _monitorTimers.values) {
      timer.cancel();
    }
    _monitorTimers.clear();
    try {
      await stopAll();
    } catch (_) {
      // Still close the controller.
    }
    for (final timer in _monitorTimers.values) {
      timer.cancel();
    }
    _monitorTimers.clear();
    await _stateController.close();
  }
}
