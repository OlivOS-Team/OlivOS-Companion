import 'dart:async';

import 'package:flutter/services.dart';

import '../core/local_paths.dart';
import '../models/instance_profile.dart';
import '../models/network_settings.dart';
import 'local_instance_runtime.dart';

/// Android runtime backed by the Chaquopy-powered `:olivos` foreground service.
class AndroidLocalInstanceRuntime implements LocalInstanceRuntimeContract {
  AndroidLocalInstanceRuntime({
    InstanceHealthChecker? healthChecker,
    this.readyTimeout = const Duration(seconds: 120),
    this.pollInterval = const Duration(milliseconds: 500),
  }) : _healthChecker = healthChecker ?? HttpInstanceHealthChecker();

  static const _channel = MethodChannel('olivos_companion/local_runtime');

  final InstanceHealthChecker _healthChecker;
  final Duration readyTimeout;
  final Duration pollInterval;

  final Map<String, LocalInstanceState> _states = {};
  final Map<String, Timer> _monitorTimers = {};
  final Map<String, int> _healthFailures = {};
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
  Future<void> start({
    required InstanceProfile profile,
    required String pythonExecutable,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String password,
    String? language,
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
    try {
      _setState(
        profile.id,
        const LocalInstanceState(
          status: LocalInstanceStateStatus.starting,
          message: 'Starting OlivOS',
        ),
      );
      await _channel.invokeMethod<bool>('startInstance', {
        'sourceDir': config.sourceDir,
        'instanceDir': config.instanceDir,
        'port': config.port,
        'password': password,
        'language': language ?? '',
      });
      final baseUrl = 'http://127.0.0.1:${config.port}';
      final deadline = DateTime.now().add(readyTimeout);
      var ready = false;
      while (DateTime.now().isBefore(deadline)) {
        ready = await _healthChecker.isReady(
          baseUrl: baseUrl,
          timeout: const Duration(seconds: 3),
        );
        if (ready) break;
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) break;
        await Future<void>.delayed(
          remaining < pollInterval ? remaining : pollInterval,
        );
      }
      if (!ready) {
        await _channel.invokeMethod<bool>('stopInstance');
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
    } on LocalInstanceException {
      rethrow;
    } catch (error) {
      _setState(
        profile.id,
        LocalInstanceState(
          status: LocalInstanceStateStatus.error,
          error: '$error',
        ),
      );
      throw LocalInstanceException('Failed to start Android instance: $error');
    }
  }

  void _startHealthMonitor(String instanceId, String baseUrl) {
    _monitorTimers.remove(instanceId)?.cancel();
    _healthFailures[instanceId] = 0;
    _monitorTimers[instanceId] = Timer.periodic(const Duration(seconds: 5), (
      timer,
    ) async {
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
      final failures = (_healthFailures[instanceId] ?? 0) + 1;
      _healthFailures[instanceId] = failures;
      if (failures < 2) return;
      timer.cancel();
      _monitorTimers.remove(instanceId);
      try {
        await _channel.invokeMethod<bool>('stopInstance');
      } catch (_) {
        // Service may already be gone.
      }
      if (_states[instanceId]?.isRunning == true) {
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
    _stopHealthMonitor(instanceId);
    _setState(
      instanceId,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.stopping,
        message: 'Stopping OlivOS',
      ),
    );
    try {
      await _channel.invokeMethod<bool>('stopInstance');
    } catch (_) {
      // Service may already be gone.
    }
    _setState(instanceId, LocalInstanceState.stopped);
  }

  @override
  Future<void> stopAll() async {
    final running = _states.entries
        .where((entry) => entry.value.isRunning || entry.value.isTransitioning)
        .map((entry) => entry.key)
        .toList();
    for (final id in running) {
      await stop(id);
    }
  }

  @override
  Future<void> dispose() async {
    for (final timer in _monitorTimers.values) {
      timer.cancel();
    }
    _monitorTimers.clear();
    await stopAll();
    await _stateController.close();
  }
}
