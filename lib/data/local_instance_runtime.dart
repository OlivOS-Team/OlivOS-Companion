import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../core/platform_capabilities.dart';
import '../models/instance_profile.dart';
import '../models/network_settings.dart';
import 'local_bootstrap.dart';
import 'local_operation_cancellation.dart';
import 'local_webui_auth.dart';
import 'local_environment.dart';
import 'local_release_bootstrap.dart';
import 'network_client.dart';
import 'pypy_runtime.dart';

enum LocalInstanceStateStatus {
  stopped,
  waiting,
  preparing,
  starting,
  running,
  stopping,
  error,
}

class LocalInstanceState {
  const LocalInstanceState({
    required this.status,
    this.message,
    this.error,
    this.pid,
    this.startedAt,
  });

  static const stopped = LocalInstanceState(
    status: LocalInstanceStateStatus.stopped,
  );

  final LocalInstanceStateStatus status;
  final String? message;
  final String? error;
  final int? pid;
  final DateTime? startedAt;

  bool get isRunning => status == LocalInstanceStateStatus.running;

  bool get isTransitioning =>
      status == LocalInstanceStateStatus.waiting ||
      status == LocalInstanceStateStatus.preparing ||
      status == LocalInstanceStateStatus.starting ||
      status == LocalInstanceStateStatus.stopping;

  LocalInstanceState copyWith({
    LocalInstanceStateStatus? status,
    String? message,
    String? error,
    int? pid,
    DateTime? startedAt,
  }) {
    return LocalInstanceState(
      status: status ?? this.status,
      message: message ?? this.message,
      error: error ?? this.error,
      pid: pid ?? this.pid,
      startedAt: startedAt ?? this.startedAt,
    );
  }

  @override
  String toString() => 'LocalInstanceState(${status.name})';
}

class LocalInstanceException implements Exception {
  const LocalInstanceException(this.message);

  final String message;

  @override
  String toString() => 'LocalInstanceException: $message';
}

abstract class InstanceHealthChecker {
  Future<bool> isReady({required String baseUrl, required Duration timeout});
}

class HttpInstanceHealthChecker implements InstanceHealthChecker {
  HttpInstanceHealthChecker({this.client});

  final http.Client? client;

  @override
  Future<bool> isReady({
    required String baseUrl,
    required Duration timeout,
  }) async {
    final activeClient = client ?? http.Client();
    try {
      final response = await activeClient
          .get(Uri.parse('$baseUrl/api/health'))
          .timeout(timeout);
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      if (client == null) activeClient.close();
    }
  }
}

typedef ProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
});

typedef ProcessTreeStopper = Future<void> Function(
  Process process,
  bool isWindows,
);

Future<void> _defaultProcessTreeStopper(Process process, bool isWindows) async {
  if (isWindows) {
    try {
      await Process.run('taskkill', [
        '/PID',
        '${process.pid}',
        '/T',
        '/F',
      ]).timeout(const Duration(seconds: 10));
    } catch (_) {
      process.kill();
    }
    return;
  }
  // Try to signal children of the booter wrapper before the parent.
  try {
    await Process.run('pkill', [
      '-TERM',
      '-P',
      '${process.pid}',
    ]).timeout(const Duration(seconds: 5));
  } catch (_) {
    // pkill may be unavailable; continue with the parent process.
  }
  process.kill(ProcessSignal.sigterm);
  try {
    await process.exitCode.timeout(const Duration(seconds: 5));
  } catch (_) {
    process.kill(ProcessSignal.sigkill);
  }
}

/// Platform-independent contract for local instance process management.
abstract class LocalInstanceRuntimeContract {
  Stream<Map<String, LocalInstanceState>> get stateStream;

  LocalInstanceState stateOf(String instanceId);

  Future<void> start({
    required InstanceProfile profile,
    required String pythonExecutable,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String password,
    String? language,
    LocalOperationCancellation? cancellation,
  });

  /// Marks an instance as preparing before external environment deployment.
  void markPreparing(String instanceId);

  /// Marks an instance as waiting for its turn in the shared start queue.
  void markWaiting(String instanceId);

  Future<void> restoreRunningInstance();

  Future<void> resetWebUiPassword({
    required InstanceProfile profile,
    required String password,
  });

  Future<void> stop(String instanceId);

  Future<void> stopAll();

  Future<void> dispose();
}

typedef PypyEnvironmentOverridesBuilder = Future<Map<String, String>> Function(
  LocalInstanceConfig config,
  LocalInstancePaths paths,
  LocalDirectories directories,
);

/// Starts, monitors and stops local OlivOS instances.
class LocalInstanceRuntime implements LocalInstanceRuntimeContract {
  LocalInstanceRuntime({
    ProcessStarter? processStarter,
    InstanceHealthChecker? healthChecker,
    ProcessTreeStopper? processTreeStopper,
    LocalBootstrap? bootstrap,
    LocalReleaseBootstrap? releaseBootstrap,
    this.readyTimeout = const Duration(seconds: 120),
    this.pollInterval = const Duration(milliseconds: 500),
    bool? isWindows,
    this.pypyEnvironmentOverridesBuilder,
  }) : _processStarter = processStarter ?? Process.start,
       _healthChecker = healthChecker ?? HttpInstanceHealthChecker(),
       _processTreeStopper = processTreeStopper ?? _defaultProcessTreeStopper,
       _bootstrap = bootstrap ?? LocalBootstrap(),
       _releaseBootstrap = releaseBootstrap ?? const LocalReleaseBootstrap(),
       _isWindows = isWindows ?? Platform.isWindows;

  final ProcessStarter _processStarter;
  final InstanceHealthChecker _healthChecker;
  final ProcessTreeStopper _processTreeStopper;
  final LocalBootstrap _bootstrap;
  final LocalReleaseBootstrap _releaseBootstrap;
  final Duration readyTimeout;
  final Duration pollInterval;
  final bool _isWindows;
  final PypyEnvironmentOverridesBuilder? pypyEnvironmentOverridesBuilder;

  final Map<String, LocalInstanceState> _states = {};
  final Map<String, Process> _processes = {};
  final Map<String, LocalInstanceConfig> _configs = {};
  final Map<String, _LogCapture> _logCaptures = {};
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

  bool isRunning(String instanceId) => _states[instanceId]?.isRunning ?? false;

  void _setState(String instanceId, LocalInstanceState state) {
    _states[instanceId] = state;
    if (!_stateController.isClosed) {
      _stateController.add(
        Map<String, LocalInstanceState>.unmodifiable(_states),
      );
    }
  }

  /// Marks the instance as preparing while the service deploys its environment.
  @override
  void markPreparing(String instanceId) {
    if (_processes.containsKey(instanceId)) return;
    _setState(
      instanceId,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.preparing,
        message: 'Preparing configuration',
      ),
    );
  }

  /// Marks the instance as queued behind another instance's startup.
  @override
  void markWaiting(String instanceId) {
    if (_processes.containsKey(instanceId)) return;
    if (_startCancellations.containsKey(instanceId)) return;
    if (stateOf(instanceId).isRunning) return;
    _setState(
      instanceId,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.waiting,
        message: 'Waiting to start',
      ),
    );
  }

  /// Bootstraps and starts a single local instance.
  ///
  /// Throws [LocalInstanceException] on failure after recording an error state.
  /// A cancelled start returns the instance to [stopped] without an error.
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
      throw LocalInstanceException(
        'Instance ${profile.id} has no local config',
      );
    }
    if (_processes.containsKey(profile.id) ||
        _startCancellations.containsKey(profile.id)) {
      throw LocalInstanceException('Instance ${profile.id} is already running');
    }
    final activeCancellation = cancellation ?? LocalOperationCancellation();
    final startDone = Completer<void>();
    _startCancellations[profile.id] = activeCancellation;
    _startFutures[profile.id] = startDone.future;
    final paths = LocalInstancePaths(config);
    final isRelease = config.isRelease;
    Process? spawnedProcess;
    _LogCapture? capture;
    StreamSubscription<String>? stdoutSub;
    StreamSubscription<String>? stderrSub;

    Future<void> cleanupSpawned() async {
      final process = spawnedProcess;
      if (process != null) {
        try {
          await _processTreeStopper(process, _isWindows);
        } catch (_) {
          try {
            process.kill();
          } catch (_) {
            // Process already exited.
          }
        }
      }
      try {
        await stdoutSub?.cancel();
      } catch (_) {
        // Ignore cancellation errors.
      }
      try {
        await stderrSub?.cancel();
      } catch (_) {
        // Ignore cancellation errors.
      }
      if (process != null) {
        _processes.remove(profile.id);
        _configs.remove(profile.id);
      }
      final activeCapture = capture;
      if (activeCapture != null) {
        _logCaptures.remove(profile.id);
        try {
          await activeCapture.close();
        } catch (_) {
          // Ignore capture close errors.
        }
      }
      if (isRelease) {
        try {
          await cleanupMeiTempDirectories(paths.dataDirectory);
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }

    try {
      activeCancellation.throwIfCancelled();
      if (isRelease && !localReleaseAssetsSupported) {
        throw const LocalInstanceException('当前平台不支持发布成品运行方式');
      }
      _setState(
        profile.id,
        const LocalInstanceState(
          status: LocalInstanceStateStatus.preparing,
          message: 'Preparing configuration',
        ),
      );
      final proxyEndpoint = await resolveProxyEndpoint(network);
      activeCancellation.throwIfCancelled();
      final Map<String, String> env;
      if (isRelease) {
        env = buildReleaseInstanceEnvironment(
          directories: directories,
          network: network,
          proxyEndpoint: proxyEndpoint,
        );
        await _releaseBootstrap.prepare(
          paths: paths,
          port: config.port,
          password: password,
          cancellation: activeCancellation,
        );
      } else {
        final pypyOverrides =
            await (pypyEnvironmentOverridesBuilder ??
                (config, paths, directories) =>
                    pypyInstanceEnvironmentOverrides(
                      config: config,
                      paths: paths,
                      directories: directories,
                    ))(config, paths, directories);
        env = buildSourceInstanceEnvironment(
          directories: directories,
          network: network,
          proxyEndpoint: proxyEndpoint,
          extra: pypyOverrides,
        );
        await LocalWebUiAuth.ensureAuthFile(
          path: paths.authPath,
          password: password,
        );
        activeCancellation.throwIfCancelled();
        await _bootstrap.prepare(
          paths: paths,
          pythonExecutable: pythonExecutable,
          sourceDir: config.sourceDir,
          port: config.port,
          environment: env,
          cancellation: activeCancellation,
        );
      }
      activeCancellation.throwIfCancelled();

      _setState(
        profile.id,
        const LocalInstanceState(
          status: LocalInstanceStateStatus.starting,
          message: 'Starting OlivOS',
        ),
      );
      await Directory(paths.logsDirectory).create(recursive: true);
      activeCancellation.throwIfCancelled();
      final String executable;
      final List<String> arguments;
      if (isRelease) {
        final configuredPath = config.executablePath?.trim();
        executable = configuredPath != null && configuredPath.isNotEmpty
            ? configuredPath
            : paths.releaseExecutablePath(isWindows: _isWindows);
        if (!await File(executable).exists()) {
          final message = 'Release executable is missing: $executable';
          _setState(
            profile.id,
            LocalInstanceState(
              status: LocalInstanceStateStatus.error,
              error: message,
            ),
          );
          throw LocalInstanceException(message);
        }
        await cleanupMeiTempDirectories(paths.dataDirectory);
        arguments = buildOlivOSReleaseStartArguments();
      } else {
        executable = pythonExecutable;
        arguments = buildOlivOSStartArguments(
          sourceDir: config.sourceDir,
          paths: paths,
        );
      }
      activeCancellation.throwIfCancelled();
      final process = await _processStarter(
        executable,
        arguments,
        workingDirectory: paths.dataDirectory,
        environment: env,
      );
      spawnedProcess = process;
      activeCancellation.throwIfCancelled();
      _processes[profile.id] = process;
      _configs[profile.id] = config;
      capture = _LogCapture(
        instanceId: profile.id,
        logFile: File(paths.logFilePath),
      );
      _logCaptures[profile.id] = capture;
      stdoutSub = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(capture.addStdout);
      stderrSub = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(capture.addStderr);

      final exitFuture = process.exitCode;
      var exited = false;
      int? exitCode;
      unawaited(
        exitFuture.then((code) {
          exited = true;
          exitCode = code;
        }),
      );

      final baseUrl = profile.baseUrl;
      final deadline = DateTime.now().add(readyTimeout);
      var ready = false;
      while (!ready && DateTime.now().isBefore(deadline)) {
        activeCancellation.throwIfCancelled();
        if (exited) break;
        final readyFuture = _healthChecker.isReady(
          baseUrl: baseUrl,
          timeout: const Duration(seconds: 3),
        );
        ready = await Future.any<bool>([
          readyFuture,
          activeCancellation.whenCancelled.then<bool>((_) => false),
        ]);
        activeCancellation.throwIfCancelled();
        if (ready || exited) break;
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
        if (!exited) {
          await _processTreeStopper(process, _isWindows);
        }
        final detail = exited
            ? 'OlivOS exited before becoming ready (exit $exitCode)'
            : 'Timed out waiting for OlivOS WebUI';
        final error = capture.tail.isEmpty
            ? detail
            : '$detail\n${capture.tail.join('\n')}';
        await stdoutSub.cancel();
        await stderrSub.cancel();
        await capture.close();
        _processes.remove(profile.id);
        _configs.remove(profile.id);
        _logCaptures.remove(profile.id);
        spawnedProcess = null;
        capture = null;
        stdoutSub = null;
        stderrSub = null;
        if (isRelease) {
          await cleanupMeiTempDirectories(paths.dataDirectory);
        }
        _setState(
          profile.id,
          LocalInstanceState(
            status: LocalInstanceStateStatus.error,
            error: error,
          ),
        );
        throw LocalInstanceException(detail);
      }

      activeCancellation.throwIfCancelled();
      _setState(
        profile.id,
        LocalInstanceState(
          status: LocalInstanceStateStatus.running,
          pid: process.pid,
          startedAt: DateTime.now(),
        ),
      );

      final activeCapture = capture;
      final activeStdout = stdoutSub;
      final activeStderr = stderrSub;
      unawaited(
        exitFuture.then((code) async {
          await activeStdout.cancel();
          await activeStderr.cancel();
          await activeCapture.close();
          if (_processes[profile.id] != process) return;
          _processes.remove(profile.id);
          _configs.remove(profile.id);
          _logCaptures.remove(profile.id);
          if (isRelease) {
            await cleanupMeiTempDirectories(paths.dataDirectory);
          }
          final current = stateOf(profile.id);
          if (current.status == LocalInstanceStateStatus.stopping ||
              current.status == LocalInstanceStateStatus.stopped) {
            _setState(profile.id, LocalInstanceState.stopped);
            return;
          }
          final detail = activeCapture.tail.isEmpty
              ? 'OlivOS exited (exit $code)'
              : 'OlivOS exited (exit $code)\n${activeCapture.tail.join('\n')}';
          _setState(
            profile.id,
            LocalInstanceState(
              status: LocalInstanceStateStatus.error,
              error: detail,
            ),
          );
        }),
      );
    } on LocalInstanceCancelledException {
      await cleanupSpawned();
      _setState(profile.id, LocalInstanceState.stopped);
      rethrow;
    } on LocalInstanceException {
      rethrow;
    } catch (error) {
      if (activeCancellation.isCancelled) {
        await cleanupSpawned();
        _setState(profile.id, LocalInstanceState.stopped);
        throw const LocalInstanceCancelledException();
      }
      _setState(
        profile.id,
        LocalInstanceState(
          status: LocalInstanceStateStatus.error,
          error: '$error',
        ),
      );
      throw LocalInstanceException('Failed to start instance: $error');
    } finally {
      if (identical(_startCancellations[profile.id], activeCancellation)) {
        _startCancellations.remove(profile.id);
        _startFutures.remove(profile.id);
      }
      if (!startDone.isCompleted) startDone.complete();
    }
  }

  @override
  Future<void> restoreRunningInstance() async {}

  @override
  Future<void> resetWebUiPassword({
    required InstanceProfile profile,
    required String password,
  }) async {
    final config = profile.local;
    if (config == null) {
      throw const LocalInstanceException('实例缺少本地配置');
    }
    if (password.isEmpty) {
      throw const LocalInstanceException('密码不能为空');
    }
    final paths = LocalInstancePaths(config);
    try {
      await LocalWebUiAuth.ensureAuthFile(
        path: paths.authPath,
        password: password,
        force: true,
      );
    } catch (error) {
      throw LocalInstanceException('重置本地实例登录凭证失败：$error');
    }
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
          // Startup cancellation is handled by the start flow.
        }
      }
    }
    final process = _processes[instanceId];
    if (process == null) {
      _configs.remove(instanceId);
      _setState(instanceId, LocalInstanceState.stopped);
      return;
    }
    _setState(
      instanceId,
      const LocalInstanceState(
        status: LocalInstanceStateStatus.stopping,
        message: 'Stopping OlivOS',
      ),
    );
    try {
      await _processTreeStopper(process, _isWindows);
    } catch (_) {
      process.kill();
    }
    _processes.remove(instanceId);
    final config = _configs.remove(instanceId);
    final capture = _logCaptures.remove(instanceId);
    if (capture != null) await capture.close();
    if (config?.isRelease == true) {
      await cleanupMeiTempDirectories(
        LocalInstancePaths(config!).dataDirectory,
      );
    }
    _setState(instanceId, LocalInstanceState.stopped);
  }

  @override
  Future<void> stopAll() async {
    final ids = <String>{
      ..._processes.keys,
      ..._startCancellations.keys,
    }.toList();
    for (final id in ids) {
      await stop(id);
    }
  }

  @override
  Future<void> dispose() async {
    await stopAll();
    await _stateController.close();
  }
}

class _LogCapture {
  _LogCapture({required this.instanceId, required this.logFile});

  static const _tailLimit = 60;

  final String instanceId;
  final File logFile;
  final List<String> tail = [];
  Future<IOSink>? _sinkFuture;
  bool _closed = false;

  Future<IOSink> _sink() {
    return _sinkFuture ??= () async {
      await logFile.parent.create(recursive: true);
      return logFile.openWrite(mode: FileMode.append);
    }();
  }

  void addStdout(String line) {
    tail.add(line);
    if (tail.length > _tailLimit) tail.removeAt(0);
    _write('$line\n');
  }

  void addStderr(String line) {
    tail.add(line);
    if (tail.length > _tailLimit) tail.removeAt(0);
    _write('[stderr] $line\n');
  }

  void _write(String text) {
    if (_closed) return;
    unawaited(_sink().then((sink) => sink.write(text)).catchError((_) {}));
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      final sink = await _sinkFuture;
      await sink?.flush();
      await sink?.close();
    } catch (_) {
      // Best-effort log close.
    }
  }
}
