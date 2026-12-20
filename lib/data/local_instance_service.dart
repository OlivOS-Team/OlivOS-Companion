import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../models/instance_profile.dart';
import '../models/local_storage_settings.dart';
import '../models/network_settings.dart';
import 'local_bootstrap.dart';
import 'local_instance_runtime.dart';
import 'local_runtime.dart';
import 'settings_store.dart';
import 'source_repository.dart';

class LocalInstanceCreation {
  const LocalInstanceCreation({
    required this.profile,
    required this.password,
    required this.snapshot,
  });

  final InstanceProfile profile;
  final String password;
  final SourceSnapshot snapshot;
}

/// High-level orchestration for creating and running local OlivOS instances.
class LocalInstanceService {
  LocalInstanceService({
    SettingsStore? settingsStore,
    SourceRepository? sourceRepository,
    LocalRuntimeManager? runtimeManager,
    this.instanceRuntime,
    LocalBootstrap? bootstrap,
    Future<LocalDirectories> Function(LocalStorageSettings settings)?
    directoriesResolver,
    Future<int> Function()? portAllocator,
    String Function()? idGenerator,
    bool? isWindows,
  }) : _settingsStore = settingsStore ?? SettingsStore(),
       _sourceRepository = sourceRepository ?? SourceRepository(),
       _runtimeManager = runtimeManager ?? LocalRuntimeManager(),
       _bootstrap = bootstrap ?? LocalBootstrap(),
       _directoriesResolver = directoriesResolver ?? LocalDirectories.resolve,
       _portAllocator = portAllocator ?? findAvailableLocalPort,
       _idGenerator = idGenerator ?? const Uuid().v4,
       _isWindows = isWindows ?? Platform.isWindows;

  final SettingsStore _settingsStore;
  final SourceRepository _sourceRepository;
  final LocalRuntimeManager _runtimeManager;
  final LocalInstanceRuntime? instanceRuntime;
  final LocalBootstrap _bootstrap;
  final Future<LocalDirectories> Function(LocalStorageSettings settings)
  _directoriesResolver;
  final Future<int> Function() _portAllocator;
  final String Function() _idGenerator;
  final bool _isWindows;

  LocalInstanceRuntime get _runtime =>
      instanceRuntime ??
      (_lazyInstanceRuntime ??= LocalInstanceRuntime(
        bootstrap: _bootstrap,
        isWindows: _isWindows,
      ));
  LocalInstanceRuntime? _lazyInstanceRuntime;

  Future<LocalInstanceCreation> createInstance({
    required String name,
    required String tag,
    required String pythonSelection,
    int? port,
    String? instanceDir,
    void Function(String message)? onProgress,
  }) async {
    final localStorage = await _settingsStore.loadLocalStorageSettings();
    final network = await _settingsStore.loadNetworkSettings();
    final directories = await _directoriesResolver(localStorage);
    final snapshot = await _sourceRepository.ensureSnapshot(
      tag: tag,
      directories: directories,
      network: network,
      onProgress: onProgress,
    );
    final id = _idGenerator();
    final chosenPort = port ?? await _portAllocator();
    final selectedInstanceDir =
        instanceDir != null && instanceDir.trim().isNotEmpty
        ? instanceDir.trim()
        : directories.instanceDirectory(id).path;
    final config = LocalInstanceConfig(
      tag: snapshot.tag,
      sourceDir: snapshot.directory,
      instanceDir: selectedInstanceDir,
      port: chosenPort,
      python: pythonSelection.trim().isEmpty
          ? LocalInstanceConfig.defaultPython
          : pythonSelection.trim(),
    );
    final profile = InstanceProfile(
      id: id,
      name: name.trim().isEmpty ? 'OlivOS ${snapshot.tag}' : name.trim(),
      baseUrl: 'http://127.0.0.1:$chosenPort',
      autoLogin: true,
      kind: InstanceKind.local,
      local: config,
    );
    return LocalInstanceCreation(
      profile: profile,
      password: LocalBootstrap.generatePassword(),
      snapshot: snapshot,
    );
  }

  /// Prepares the venv and starts [profile] (must be a local instance).
  Future<void> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    void Function(String message)? onProgress,
  }) async {
    final config = profile.local;
    if (config == null) {
      throw const LocalInstanceException('实例缺少本地配置');
    }
    final localStorage = await _settingsStore.loadLocalStorageSettings();
    final network = await _settingsStore.loadNetworkSettings();
    final directories = await _directoriesResolver(localStorage);
    final paths = LocalInstancePaths(config);
    final pythonExecutable = await _runtimeManager.prepareEnvironment(
      paths: paths,
      config: config,
      directories: directories,
      network: network,
      onProgress: onProgress,
    );
    await _runtime.start(
      profile: profile,
      pythonExecutable: pythonExecutable,
      directories: directories,
      network: network,
      password: password,
      language: language,
    );
  }

  Future<void> stopInstance(String instanceId) => _runtime.stop(instanceId);

  Future<void> stopAll() => _runtime.stopAll();

  LocalInstanceState stateOf(String instanceId) => _runtime.stateOf(instanceId);

  Stream<Map<String, LocalInstanceState>> get stateStream =>
      _runtime.stateStream;

  Future<void> dispose() async {
    await _lazyInstanceRuntime?.dispose();
  }
}

/// Default port allocator: tries ports starting at 20480 on loopback IPv4.
Future<int> findAvailableLocalPort({
  int startPort = 20480,
  int attempts = 100,
  Future<bool> Function(int port)? isAvailable,
}) async {
  final checker = isAvailable ?? _isLoopbackPortAvailable;
  for (var offset = 0; offset < attempts; offset++) {
    final port = startPort + offset;
    if (port > 65535) break;
    if (await checker(port)) return port;
  }
  throw LocalInstanceException('无法在 $startPort 起找到可用的本地端口');
}

Future<bool> _isLoopbackPortAvailable(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } catch (_) {
    return false;
  }
}

/// Builds the default per-instance data directory under [directories].
String defaultInstanceDirectoryFor(
  LocalDirectories directories,
  String instanceId,
) {
  return p.join(directories.instances.path, instanceId);
}

/// Converts local paths/network settings into defaults for UI forms.
LocalStorageSettings localSettingsForPaths({
  String? sourcesDir,
  String? instancesDir,
  String? runtimeDir,
  String? cacheDir,
}) {
  return LocalStorageSettings(
    sourcesDir: sourcesDir,
    instancesDir: instancesDir,
    runtimeDir: runtimeDir,
    cacheDir: cacheDir,
  );
}

/// Exposes network settings default for callers that need it.
const defaultNetworkSettings = NetworkSettings();
