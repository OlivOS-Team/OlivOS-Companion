import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import '../core/runtime_service_lock.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import 'local_instance_runtime.dart';
import 'local_instance_service.dart';
import 'local_operation_cancellation.dart';
import 'local_runtime_service_protocol.dart';

class LocalRuntimeServiceAlreadyRunningException implements Exception {
  const LocalRuntimeServiceAlreadyRunningException();

  @override
  String toString() =>
      'LocalRuntimeServiceAlreadyRunningException: service already running';
}

/// Hosts one local instance runtime service for all desktop windows.
///
/// Runs inside a dedicated headless app process. Windows connect over a
/// loopback WebSocket authenticated with a random token stored in the app data
/// directory.
class LocalRuntimeServiceHost {
  LocalRuntimeServiceHost({
    required this.service,
    this.dataDirectory,
    Future<bool> Function()? acquireLock,
    this.enableIdleExit = true,
  }) : _acquireLock = acquireLock ?? RuntimeServiceLock.acquire;

  final LocalInstanceService service;
  final Directory? dataDirectory;
  final Future<bool> Function() _acquireLock;
  final bool enableIdleExit;

  HttpServer? _server;
  String? _token;
  File? _discoveryFile;
  StreamSubscription<Map<String, LocalInstanceState>>? _stateSubscription;
  final Set<WebSocket> _clients = {};
  final Map<WebSocket, Map<String, LocalOperationCancellation>>
  _clientCancellations = {};
  final Map<String, LocalInstanceState> _states = {};
  final Completer<void> _done = Completer<void>();
  Future<void> _operationTail = Future<void>.value();
  Timer? _idleTimer;
  Timer? _startupTimer;
  bool _everHadClient = false;
  bool _closed = false;

  Uri? get webSocketUri => _server == null || _token == null
      ? null
      : Uri.parse('ws://127.0.0.1:${_server!.port}/ws?token=$_token');

  Future<void> get done => _done.future;

  Future<void> start() async {
    if (_server != null || _closed) return;
    final acquired = await _acquireLock();
    if (!acquired) {
      throw const LocalRuntimeServiceAlreadyRunningException();
    }
    _stateSubscription = service.stateStream.listen((states) {
      _states
        ..clear()
        ..addAll(states);
      _broadcastState();
      _scheduleIdleExit();
    });
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _token = _generateToken();
    final directory = dataDirectory ?? await AppPaths.dataDirectory();
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, runtimeServiceDiscoveryFileName));
    _discoveryFile = file;
    final discovery = RuntimeServiceDiscovery(
      port: server.port,
      token: _token!,
      pid: pid,
    );
    final temp = File(
      '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    await temp.writeAsString(jsonEncode(discovery.toJson()), flush: true);
    try {
      await temp.rename(file.path);
    } catch (_) {
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {
          // Best-effort replacement below.
        }
      }
      await temp.rename(file.path);
    }
    unawaited(_serve(server));
    if (enableIdleExit) {
      _startupTimer = Timer(const Duration(seconds: 30), () {
        if (!_everHadClient) unawaited(_finish());
      });
    }
  }

  Future<void> _serve(HttpServer server) async {
    try {
      await for (final request in server) {
        if (_closed) {
          try {
            request.response.statusCode = HttpStatus.serviceUnavailable;
            await request.response.close();
          } catch (_) {
            // Server/client already gone.
          }
          continue;
        }
        if (request.uri.path != '/ws') {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          continue;
        }
        _handleWebSocket(request);
      }
    } catch (_) {
      // Server closed.
    }
  }

  void _handleWebSocket(HttpRequest request) {
    final authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    final queryToken = request.uri.queryParameters['token'];
    final token = _token;
    if (token == null ||
        (authorization != 'Bearer $token' && queryToken != token)) {
      request.response.statusCode = HttpStatus.forbidden;
      unawaited(request.response.close());
      return;
    }
    WebSocketTransformer.upgrade(request)
        .then(_attachClient, onError: (Object _) {});
  }

  void _attachClient(WebSocket socket) {
    if (_closed) {
      unawaited(socket.close());
      return;
    }
    _clients.add(socket);
    _clientCancellations[socket] = <String, LocalOperationCancellation>{};
    _everHadClient = true;
    _startupTimer?.cancel();
    _startupTimer = null;
    _idleTimer?.cancel();
    _idleTimer = null;
    _send(socket, <String, Object?>{
      'type': 'state',
      'states': _encodedStates(),
    });
    socket.listen(
      (data) => unawaited(_handleMessage(socket, data)),
      onDone: () => _detachClient(socket),
      onError: (Object _) => _detachClient(socket),
      cancelOnError: false,
    );
  }

  void _detachClient(WebSocket socket) {
    _clients.remove(socket);
    _clientCancellations.remove(socket);
    _scheduleIdleExit();
  }

  void _scheduleIdleExit() {
    if (!enableIdleExit || _closed || !_everHadClient) return;
    if (_clients.isNotEmpty) {
      _idleTimer?.cancel();
      _idleTimer = null;
      return;
    }
    if (_hasActiveInstance()) {
      _idleTimer?.cancel();
      _idleTimer = null;
      return;
    }
    _idleTimer ??= Timer(const Duration(seconds: 3), () {
      _idleTimer = null;
      if (!_closed && _clients.isEmpty && !_hasActiveInstance()) {
        unawaited(_finish());
      }
    });
  }

  bool _hasActiveInstance() =>
      _states.values.any((state) => state.isRunning || state.isTransitioning);

  Map<String, Object?> _encodedStates() {
    return <String, Object?>{
      for (final entry in _states.entries)
        entry.key: encodeLocalInstanceState(entry.value),
    };
  }

  void _broadcastState() {
    if (_clients.isEmpty) return;
    final message = <String, Object?>{
      'type': 'state',
      'states': _encodedStates(),
    };
    for (final client in _clients.toList()) {
      _send(client, message);
    }
  }

  void _send(WebSocket socket, Map<String, Object?> message) {
    try {
      socket.add(encodeJsonMessage(message));
    } catch (_) {
      // Socket closed.
    }
  }

  Future<void> _handleMessage(WebSocket socket, Object? raw) async {
    final message = decodeJsonMessage(raw);
    if (message == null) return;
    final id = message['id'];
    final method = message['method'];
    if (method is! String) return;
    final rawParams = message['params'];
    final params = rawParams is Map
        ? Map<String, dynamic>.from(rawParams)
        : <String, dynamic>{};
    if (method == 'cancelOperation') {
      final requestId = params['requestId'];
      final key = requestId == null ? null : '$requestId';
      final token = key == null ? null : _clientCancellations[socket]?[key];
      token?.cancel();
      _send(socket, <String, Object?>{
        'type': 'response',
        'id': id,
        'ok': true,
        'result': <String, Object?>{'cancelled': token != null},
      });
      return;
    }
    final cancellation = LocalOperationCancellation();
    final key = '$id';
    final socketMap = _clientCancellations.putIfAbsent(
      socket,
      () => <String, LocalOperationCancellation>{},
    );
    socketMap[key] = cancellation;
    try {
      final result = await _dispatch(
        method,
        params,
        (progress) => _send(socket, <String, Object?>{
          'type': 'progress',
          'id': id,
          'progress': encodeProgress(progress),
        }),
        cancellation,
      );
      _send(socket, <String, Object?>{
        'type': 'response',
        'id': id,
        'ok': true,
        'result': result,
      });
    } catch (error) {
      final cancelled =
          error is LocalInstanceCancelledException || cancellation.isCancelled;
      final detail = cancelled
          ? '已取消'
          : error is LocalInstanceException
          ? error.message
          : '$error';
      _send(socket, <String, Object?>{
        'type': 'response',
        'id': id,
        'ok': false,
        if (cancelled) 'code': runtimeServiceCancelledCode,
        'error': detail,
      });
    } finally {
      final current = _clientCancellations[socket];
      if (current != null && identical(current[key], cancellation)) {
        current.remove(key);
      }
    }
  }

  Future<T> _enqueue<T>(
    Future<T> Function() action, {
    LocalOperationCancellation? cancellation,
  }) {
    final result = _operationTail.then((_) async {
      cancellation?.throwIfCancelled();
      return action();
    });
    _operationTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  InstanceProfile _profileFromParams(Map<String, dynamic> params) {
    final raw = params['profile'];
    if (raw is! Map) {
      throw const FormatException('Missing instance profile');
    }
    return InstanceProfile.fromJson(Map<String, dynamic>.from(raw));
  }

  Future<Object?> _dispatch(
    String method,
    Map<String, dynamic> params,
    void Function(LocalDeploymentProgress progress) onProgress,
    LocalOperationCancellation? cancellation,
  ) async {
    switch (method) {
      case 'getState':
        return <String, Object?>{'states': _encodedStates()};
      case 'requiresDeployment':
        return await service.requiresDeployment(_profileFromParams(params));
      case 'createInstance':
        return _enqueue(() async {
          final creation = await service.createInstance(
            instanceId: params['instanceId'] as String?,
            name: params['name'] as String? ?? '',
            tag: params['tag'] as String? ?? '',
            pythonSelection: params['pythonSelection'] as String? ?? '',
            runtimeMode: LocalRuntimeMode.parse(params['runtimeMode']),
            port: params['port'] is int ? params['port'] as int : null,
            instanceDir: params['instanceDir'] as String?,
            onProgress: onProgress,
            cancellation: cancellation,
          );
          return _encodeCreationResult(creation);
        }, cancellation: cancellation);
      case 'claimAutoStart':
        return await service.claimAutoStart();
      case 'startInstance':
        final profile = _profileFromParams(params);
        // Startup queueing is handled inside LocalInstanceService so waiting
        // states are observable and starts remain ordered by request arrival.
        final started = await service.startInstance(
          profile: profile,
          password: params['password'] as String? ?? '',
          language: params['language'] as String?,
          onProgress: onProgress,
          cancellation: cancellation,
        );
        return <String, Object?>{'profile': started.toJson()};
      case 'restoreRunningInstance':
        await service.restoreRunningInstance();
        return null;
      case 'resetInstanceCredentials':
        final profile = _profileFromParams(params);
        final password = params['password'];
        if (password is! String || password.isEmpty) {
          throw const FormatException('Missing password');
        }
        return _enqueue(() async {
          await service.resetInstanceCredentials(
            profile,
            password,
            cancellation: cancellation,
          );
          return null;
        }, cancellation: cancellation);
      case 'stopInstance':
        final instanceId = params['instanceId'];
        if (instanceId is! String) {
          throw const FormatException('Missing instance id');
        }
        await service.stopInstance(instanceId);
        return null;
      case 'stopAll':
        await service.stopAll();
        return null;
      case 'windowCount':
        return _clients.length;
      case 'quitAllWindows':
        final message = <String, Object?>{'type': 'quit'};
        for (final client in _clients.toList()) {
          _send(client, message);
        }
        return null;
      case 'updateInstanceSource':
        final profile = _profileFromParams(params);
        return _enqueue(() async {
          final result = await service.updateInstanceSource(
            profile: profile,
            tag: params['tag'] as String? ?? '',
            pythonSelection: params['pythonSelection'] as String?,
            runtimeMode: params['runtimeMode'] is String
                ? LocalRuntimeMode.parse(params['runtimeMode'])
                : null,
            onProgress: onProgress,
            cancellation: cancellation,
          );
          return <String, Object?>{
            'profile': result.profile.toJson(),
            'snapshot': result.snapshot == null
                ? null
                : encodeSourceSnapshot(result.snapshot!),
            'releaseExecutable': result.releaseExecutable == null
                ? null
                : encodeReleaseExecutableInfo(result.releaseExecutable!),
            'wasRunning': result.wasRunning,
            'unchanged': result.unchanged,
          };
        }, cancellation: cancellation);
      case 'listPackages':
        final profile = _profileFromParams(params);
        final packages = await service.listPackages(profile);
        return [
          for (final package in packages)
            <String, Object?>{'name': package.name, 'version': package.version},
        ];
      case 'exportRequirements':
        return await service.exportRequirements(_profileFromParams(params));
      case 'installPackage':
        final profile = _profileFromParams(params);
        return _enqueue(() async {
          await service.installPackage(
            profile,
            params['specifier'] as String? ?? '',
          );
          return null;
        });
      case 'upgradePackage':
        final profile = _profileFromParams(params);
        return _enqueue(() async {
          await service.upgradePackage(
            profile,
            params['specifier'] as String? ?? '',
          );
          return null;
        });
      case 'uninstallPackage':
        final profile = _profileFromParams(params);
        return _enqueue(() async {
          await service.uninstallPackage(
            profile,
            params['package'] as String? ?? '',
          );
          return null;
        });
      case 'venvSizeBytes':
        return await service.venvSizeBytes(_profileFromParams(params));
      case 'rebuildEnvironment':
        final profile = _profileFromParams(params);
        return _enqueue(() async {
          await service.rebuildEnvironment(
            profile,
            onProgress: onProgress,
            cancellation: cancellation,
          );
          return null;
        }, cancellation: cancellation);
      case 'inspectInstanceDataArchive':
        final archivePath = params['archivePath'];
        if (archivePath is! String || archivePath.isEmpty) {
          throw const FormatException('Missing archive path');
        }
        return encodeInstanceArchiveInfo(
          await service.inspectInstanceDataArchive(archivePath),
        );
      case 'exportInstanceData':
        final profile = _profileFromParams(params);
        final destinationPath = params['destinationPath'];
        if (destinationPath is! String || destinationPath.isEmpty) {
          throw const FormatException('Missing destination path');
        }
        final appVersion = params['appVersion'];
        return _enqueue(() async {
          return await service.exportInstanceData(
            profile: profile,
            destinationPath: destinationPath,
            appVersion: appVersion is String ? appVersion : null,
            onProgress: onProgress,
            cancellation: cancellation,
          );
        }, cancellation: cancellation);
      case 'importInstanceData':
        final archivePath = params['archivePath'];
        if (archivePath is! String || archivePath.isEmpty) {
          throw const FormatException('Missing archive path');
        }
        return _enqueue(() async {
          final creation = await service.importInstanceData(
            archivePath: archivePath,
            instanceId: params['instanceId'] as String?,
            name: params['name'] as String?,
            tag: params['tag'] as String?,
            pythonSelection: params['pythonSelection'] as String?,
            runtimeMode: params['runtimeMode'] is String
                ? LocalRuntimeMode.parse(params['runtimeMode'])
                : null,
            port: params['port'] is int ? params['port'] as int : null,
            instanceDir: params['instanceDir'] as String?,
            onProgress: onProgress,
            cancellation: cancellation,
          );
          return _encodeCreationResult(creation);
        }, cancellation: cancellation);
      default:
        throw FormatException('Unknown runtime service method: $method');
    }
  }

  Map<String, Object?> _encodeCreationResult(LocalInstanceCreation creation) {
    return <String, Object?>{
      'profile': creation.profile.toJson(),
      'password': creation.password,
      'snapshot': creation.snapshot == null
          ? null
          : encodeSourceSnapshot(creation.snapshot!),
      'releaseExecutable': creation.releaseExecutable == null
          ? null
          : encodeReleaseExecutableInfo(creation.releaseExecutable!),
    };
  }

  Future<void> _finish() async {
    await close();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _startupTimer?.cancel();
    _startupTimer = null;
    _idleTimer?.cancel();
    _idleTimer = null;
    await _stateSubscription?.cancel();
    _stateSubscription = null;
    for (final client in _clients.toList()) {
      try {
        await client.close();
      } catch (_) {
        // Already closed.
      }
    }
    _clients.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {
        // Already closed.
      }
    }
    final file = _discoveryFile;
    _discoveryFile = null;
    if (file != null) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Best-effort cleanup.
      }
    }
    try {
      await service.dispose();
    } catch (_) {
      // Best-effort cleanup.
    }
    if (!_done.isCompleted) _done.complete();
  }

  String _generateToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}

/// Entrypoint for the headless desktop runtime service process.
Future<void> runLocalRuntimeService() async {
  final host = LocalRuntimeServiceHost(service: LocalInstanceService());
  try {
    await host.start();
  } catch (_) {
    exit(0);
  }
  await host.done;
  exit(0);
}
