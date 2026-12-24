import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import 'local_data_archive.dart';
import 'local_instance_runtime.dart';
import 'local_instance_service.dart';
import 'local_operation_cancellation.dart';
import 'local_runtime.dart';
import 'local_runtime_service_protocol.dart';

/// UI-side proxy that routes all desktop local instance operations to the
/// single shared local runtime service process.
class LocalInstanceServiceClient extends LocalInstanceService {
  LocalInstanceServiceClient({
    this.dataDirectory,
    bool autoConnect = true,
    Future<Process?> Function()? serviceLauncher,
    this.connectTimeout = const Duration(seconds: 20),
  }) : _serviceLauncher = serviceLauncher ?? _defaultServiceLauncher,
       super() {
    if (autoConnect) {
      unawaited(ensureConnected().catchError((Object _) {}));
    }
  }

  final Directory? dataDirectory;
  final Future<Process?> Function() _serviceLauncher;
  final Duration connectTimeout;

  /// Invoked when the runtime service asks all windows to quit.
  Future<void> Function()? onQuitRequested;

  WebSocket? _socket;
  bool _connected = false;
  bool _disposed = false;
  Future<void>? _connecting;
  Timer? _reconnectTimer;
  int _nextRequestId = 0;
  final Map<String, Completer<dynamic>> _pending = {};
  final Map<String, LocalDeploymentProgressCallback> _progress = {};
  final Map<String, LocalOperationCancellation> _cancellations = {};
  final Map<String, void Function()> _cancelListeners = {};
  final Map<String, LocalInstanceState> _states = {};
  final StreamController<Map<String, LocalInstanceState>> _stateController =
      StreamController<Map<String, LocalInstanceState>>.broadcast();

  static Future<Process?> _defaultServiceLauncher() async {
    return Process.start(
      Platform.resolvedExecutable,
      const [runtimeServiceFlag],
      environment: <String, String>{
        ...Platform.environment,
        runtimeServiceEnvVar: '1',
      },
      mode: ProcessStartMode.detached,
    );
  }

  Future<File> _discoveryFile() async {
    final directory = dataDirectory ?? await AppPaths.dataDirectory();
    return File(p.join(directory.path, runtimeServiceDiscoveryFileName));
  }

  Future<RuntimeServiceDiscovery?> _readDiscovery() async {
    try {
      final file = await _discoveryFile();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      return RuntimeServiceDiscovery.tryParse(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> ensureConnected() {
    if (_disposed) {
      return Future<void>.error(const LocalInstanceException('本地实例管理服务已关闭'));
    }
    if (_connected && _socket != null) return Future<void>.value();
    final existing = _connecting;
    if (existing != null) return existing;
    final future = _doConnect();
    _connecting = future;
    return future.whenComplete(() {
      if (identical(_connecting, future)) _connecting = null;
    });
  }

  Future<void> _doConnect() async {
    final initial = await _readDiscovery();
    if (initial != null && await _tryConnect(initial)) {
      await _fetchInitialState();
      return;
    }
    Object? launchError;
    try {
      await _serviceLauncher();
    } catch (error) {
      launchError = error;
    }
    final deadline = DateTime.now().add(connectTimeout);
    String? lastAttemptKey;
    var attempt = 0;
    while (DateTime.now().isBefore(deadline)) {
      if (_disposed) {
        throw const LocalInstanceException('本地实例管理服务已关闭');
      }
      final candidate = await _readDiscovery();
      if (candidate != null) {
        final key = '${candidate.port}:${candidate.token}';
        if (key != lastAttemptKey || attempt % 7 == 0) {
          lastAttemptKey = key;
          if (await _tryConnect(candidate)) {
            await _fetchInitialState();
            return;
          }
        }
      }
      attempt++;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw LocalInstanceException(
      launchError == null ? '无法连接本地实例管理服务' : '无法启动本地实例管理服务：$launchError',
    );
  }

  Future<bool> _tryConnect(RuntimeServiceDiscovery discovery) async {
    WebSocket? socket;
    try {
      socket = await WebSocket.connect(
        discovery.webSocketUri.toString(),
        headers: <String, dynamic>{
          HttpHeaders.authorizationHeader: 'Bearer ${discovery.token}',
        },
      ).timeout(const Duration(seconds: 1));
    } catch (_) {
      try {
        await socket?.close();
      } catch (_) {
        // Ignore cleanup failure.
      }
      return false;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socket = socket;
    _connected = true;
    socket.listen(
      (data) => _handleSocketMessage(data),
      onDone: () => _handleSocketClosed(socket!),
      onError: (Object _) => _handleSocketClosed(socket!),
      cancelOnError: false,
    );
    return true;
  }

  Future<void> _fetchInitialState() async {
    try {
      final result = await _sendRequest('getState', const <String, Object?>{});
      _applyStateResult(result);
    } catch (_) {
      // The host also sends an initial state event; ignore failures here.
    }
  }

  void _handleSocketClosed(WebSocket socket) {
    if (!identical(_socket, socket)) return;
    _socket = null;
    _connected = false;
    final error = const LocalInstanceException('本地实例管理服务连接已断开');
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
    _progress.clear();
    for (final entry in _cancellations.entries) {
      final listener = _cancelListeners[entry.key];
      if (listener != null) entry.value.removeListener(listener);
    }
    _cancellations.clear();
    _cancelListeners.clear();
    if (!_disposed) {
      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(const Duration(seconds: 2), () {
        if (!_disposed && !_connected) {
          unawaited(ensureConnected().catchError((Object _) {}));
        }
      });
    }
  }

  void _handleSocketMessage(Object? raw) {
    final message = decodeJsonMessage(raw);
    if (message == null) return;
    switch (message['type']) {
      case 'quit':
        final callback = onQuitRequested;
        if (callback != null) unawaited(callback());
        return;
      case 'state':
        final states = message['states'];
        if (states is Map) {
          _states
            ..clear()
            ..addEntries(
              states.entries.map(
                (entry) => MapEntry(
                  '${entry.key}',
                  decodeLocalInstanceState(entry.value),
                ),
              ),
            );
          _emitStates();
        }
        return;
      case 'response':
        final id = '${message['id']}';
        final completer = _pending[id];
        if (completer == null || completer.isCompleted) return;
        if (message['ok'] == true) {
          completer.complete(message['result']);
        } else {
          final detail = message['error'];
          final cancelled =
              message['code'] == runtimeServiceCancelledCode ||
              (_cancellations[id]?.isCancelled ?? false);
          if (cancelled) {
            completer.completeError(
              LocalInstanceCancelledException(
                detail is String && detail.isNotEmpty ? detail : '已取消',
              ),
            );
          } else {
            completer.completeError(
              LocalInstanceException(
                detail is String && detail.isNotEmpty ? detail : '本地实例操作失败',
              ),
            );
          }
        }
        return;
      case 'progress':
        final id = '${message['id']}';
        final callback = _progress[id];
        if (callback != null) {
          callback(decodeProgress(message['progress']));
        }
        return;
    }
  }

  void _applyStateResult(Object? result) {
    if (result is! Map) return;
    final states = result['states'];
    if (states is! Map) return;
    _states
      ..clear()
      ..addEntries(
        states.entries.map(
          (entry) =>
              MapEntry('${entry.key}', decodeLocalInstanceState(entry.value)),
        ),
      );
    _emitStates();
  }

  void _emitStates() {
    if (!_stateController.isClosed) {
      _stateController.add(
        Map<String, LocalInstanceState>.unmodifiable(_states),
      );
    }
  }

  Future<dynamic> _sendRequest(
    String method,
    Map<String, Object?> params, {
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) {
    final socket = _socket;
    if (socket == null || !_connected) {
      return Future<dynamic>.error(const LocalInstanceException('本地实例管理服务未连接'));
    }
    if (cancellation?.isCancelled ?? false) {
      return Future<dynamic>.error(const LocalInstanceCancelledException());
    }
    final id = '${++_nextRequestId}';
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    if (onProgress != null) _progress[id] = onProgress;
    void sendCancel() {
      final activeSocket = _socket;
      if (activeSocket == null || !_connected) return;
      try {
        activeSocket.add(
          encodeJsonMessage(<String, Object?>{
            'id': 'cancel-$id-${++_nextRequestId}',
            'method': 'cancelOperation',
            'params': <String, Object?>{'requestId': id},
          }),
        );
      } catch (_) {
        // Best-effort cancellation; the connection error handles cleanup.
      }
    }

    if (cancellation != null) {
      _cancellations[id] = cancellation;
      _cancelListeners[id] = sendCancel;
      cancellation.addListener(sendCancel);
    }
    try {
      socket.add(
        encodeJsonMessage(<String, Object?>{
          'id': id,
          'method': method,
          'params': params,
        }),
      );
    } catch (error) {
      _pending.remove(id);
      _progress.remove(id);
      final token = _cancellations.remove(id);
      final listener = _cancelListeners.remove(id);
      if (token != null && listener != null) token.removeListener(listener);
      return Future<dynamic>.error(LocalInstanceException('发送本地实例请求失败：$error'));
    }
    return completer.future.whenComplete(() {
      _pending.remove(id);
      _progress.remove(id);
      final token = _cancellations.remove(id);
      final listener = _cancelListeners.remove(id);
      if (token != null && listener != null) token.removeListener(listener);
    });
  }

  Future<dynamic> _request(
    String method,
    Map<String, Object?> params, {
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    await ensureConnected();
    return _sendRequest(
      method,
      params,
      onProgress: onProgress,
      cancellation: cancellation,
    );
  }

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream {
    return Stream<Map<String, LocalInstanceState>>.multi((listener) {
      listener.add(Map<String, LocalInstanceState>.unmodifiable(_states));
      final subscription = _stateController.stream.listen(
        listener.add,
        onError: listener.addError,
        onDone: listener.close,
      );
      listener.onCancel = subscription.cancel;
    });
  }

  @override
  LocalInstanceState stateOf(String instanceId) =>
      _states[instanceId] ?? LocalInstanceState.stopped;

  @override
  Future<LocalInstanceCreation> createInstance({
    String? instanceId,
    required String name,
    required String tag,
    required String pythonSelection,
    LocalRuntimeMode runtimeMode = LocalRuntimeMode.source,
    int? port,
    String? instanceDir,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'createInstance',
      <String, Object?>{
        'instanceId': ?instanceId,
        'name': name,
        'tag': tag,
        'pythonSelection': pythonSelection,
        'runtimeMode': runtimeMode.name,
        'port': ?port,
        'instanceDir': ?instanceDir,
      },
      onProgress: onProgress,
      cancellation: cancellation,
    );
    return _decodeCreationResult(result);
  }

  LocalInstanceCreation _decodeCreationResult(Object? result) {
    final map = result is Map ? Map<String, dynamic>.from(result) : const {};
    final profileRaw = map['profile'];
    if (profileRaw is! Map) {
      throw const LocalInstanceException('本地实例服务返回了无效的实例配置');
    }
    return LocalInstanceCreation(
      profile: InstanceProfile.fromJson(Map<String, dynamic>.from(profileRaw)),
      password: map['password'] as String? ?? '',
      snapshot: map['snapshot'] == null
          ? null
          : decodeSourceSnapshot(map['snapshot']),
      releaseExecutable: decodeReleaseExecutableInfo(map['releaseExecutable']),
    );
  }

  @override
  Future<bool> requiresDeployment(InstanceProfile profile) async {
    final result = await _request('requiresDeployment', <String, Object?>{
      'profile': profile.toJson(),
    });
    return result == true;
  }

  @override
  Future<InstanceProfile> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'startInstance',
      <String, Object?>{
        'profile': profile.toJson(),
        'password': password,
        'language': ?language,
      },
      onProgress: onProgress,
      cancellation: cancellation,
    );
    if (result is Map && result['profile'] is Map) {
      return InstanceProfile.fromJson(
        Map<String, dynamic>.from(result['profile'] as Map),
      );
    }
    return profile;
  }

  @override
  Future<bool> claimAutoStart() async {
    final result = await _request('claimAutoStart', const <String, Object?>{});
    return result == true;
  }

  @override
  Future<void> resetInstanceCredentials(
    InstanceProfile profile,
    String newPassword, {
    LocalOperationCancellation? cancellation,
  }) async {
    await _request('resetInstanceCredentials', <String, Object?>{
      'profile': profile.toJson(),
      'password': newPassword,
    }, cancellation: cancellation);
  }

  @override
  Future<void> restoreRunningInstance() async {}

  @override
  Future<void> stopInstance(String instanceId) async {
    await _request('stopInstance', <String, Object?>{'instanceId': instanceId});
  }

  @override
  Future<void> stopAll() async {
    await _request('stopAll', const <String, Object?>{});
  }

  /// Number of connected desktop windows, including this one.
  Future<int> windowCount() async {
    final result = await _request('windowCount', const <String, Object?>{});
    return result is int && result > 0 ? result : 1;
  }

  /// Asks every connected desktop window to quit.
  Future<void> quitAllWindows() async {
    await _request('quitAllWindows', const <String, Object?>{});
  }

  @override
  Future<LocalInstanceUpdateResult> updateInstanceSource({
    required InstanceProfile profile,
    required String tag,
    String? pythonSelection,
    LocalRuntimeMode? runtimeMode,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'updateInstanceSource',
      <String, Object?>{
        'profile': profile.toJson(),
        'tag': tag,
        'pythonSelection': ?pythonSelection,
        'runtimeMode': ?runtimeMode?.name,
      },
      onProgress: onProgress,
      cancellation: cancellation,
    );
    final map = result is Map ? Map<String, dynamic>.from(result) : const {};
    final profileRaw = map['profile'];
    if (profileRaw is! Map) {
      throw const LocalInstanceException('本地实例服务返回了无效的实例配置');
    }
    return LocalInstanceUpdateResult(
      profile: InstanceProfile.fromJson(Map<String, dynamic>.from(profileRaw)),
      snapshot: map['snapshot'] == null
          ? null
          : decodeSourceSnapshot(map['snapshot']),
      releaseExecutable: decodeReleaseExecutableInfo(map['releaseExecutable']),
      wasRunning: map['wasRunning'] == true,
      unchanged: map['unchanged'] == true,
    );
  }

  @override
  Future<List<LocalPackageInfo>> listPackages(InstanceProfile profile) async {
    final result = await _request('listPackages', <String, Object?>{
      'profile': profile.toJson(),
    });
    final packages = <LocalPackageInfo>[];
    if (result is List) {
      for (final item in result) {
        if (item is! Map) continue;
        final name = item['name'];
        final version = item['version'];
        if (name is String && version is String) {
          packages.add(LocalPackageInfo(name: name, version: version));
        }
      }
    }
    return packages;
  }

  @override
  Future<String> exportRequirements(InstanceProfile profile) async {
    final result = await _request('exportRequirements', <String, Object?>{
      'profile': profile.toJson(),
    });
    return result is String ? result : '';
  }

  @override
  Future<void> installPackage(InstanceProfile profile, String specifier) async {
    await _request('installPackage', <String, Object?>{
      'profile': profile.toJson(),
      'specifier': specifier,
    });
  }

  @override
  Future<void> upgradePackage(InstanceProfile profile, String specifier) async {
    await _request('upgradePackage', <String, Object?>{
      'profile': profile.toJson(),
      'specifier': specifier,
    });
  }

  @override
  Future<void> uninstallPackage(InstanceProfile profile, String package) async {
    await _request('uninstallPackage', <String, Object?>{
      'profile': profile.toJson(),
      'package': package,
    });
  }

  @override
  Future<int> venvSizeBytes(InstanceProfile profile) async {
    final result = await _request('venvSizeBytes', <String, Object?>{
      'profile': profile.toJson(),
    });
    return result is int ? result : 0;
  }

  @override
  Future<void> rebuildEnvironment(
    InstanceProfile profile, {
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    await _request(
      'rebuildEnvironment',
      <String, Object?>{'profile': profile.toJson()},
      onProgress: onProgress,
      cancellation: cancellation,
    );
  }

  @override
  Future<LocalInstanceArchiveInfo> inspectInstanceDataArchive(
    String archivePath, {
    LocalInstanceArchiveLimits limits = const LocalInstanceArchiveLimits(),
  }) async {
    final result = await _request('inspectInstanceDataArchive', {
      'archivePath': archivePath,
    });
    try {
      return decodeInstanceArchiveInfo(result);
    } catch (error) {
      throw LocalInstanceException('读取数据包失败：$error');
    }
  }

  @override
  Future<String> exportInstanceData({
    required InstanceProfile profile,
    required String destinationPath,
    String? appVersion,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'exportInstanceData',
      <String, Object?>{
        'profile': profile.toJson(),
        'destinationPath': destinationPath,
        'appVersion': ?appVersion,
      },
      onProgress: onProgress,
      cancellation: cancellation,
    );
    return result is String ? result : destinationPath;
  }

  @override
  Future<LocalInstanceCreation> importInstanceData({
    required String archivePath,
    String? instanceId,
    String? name,
    String? tag,
    String? pythonSelection,
    LocalRuntimeMode? runtimeMode,
    int? port,
    String? instanceDir,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'importInstanceData',
      <String, Object?>{
        'archivePath': archivePath,
        'instanceId': ?instanceId,
        'tag': ?tag,
        'name': ?name,
        'pythonSelection': ?pythonSelection,
        'runtimeMode': ?runtimeMode?.name,
        'port': ?port,
        'instanceDir': ?instanceDir,
      },
      onProgress: onProgress,
      cancellation: cancellation,
    );
    return _decodeCreationResult(result);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final socket = _socket;
    _socket = null;
    _connected = false;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {
        // Already closed.
      }
    }
    final error = const LocalInstanceException('本地实例管理服务已关闭');
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
    _progress.clear();
    if (!_stateController.isClosed) await _stateController.close();
  }
}
