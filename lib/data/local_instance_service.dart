import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../core/platform_capabilities.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import '../models/local_storage_settings.dart';
import '../models/network_settings.dart';
import 'android_local_instance_runtime.dart';
import 'local_bootstrap.dart';
import 'local_environment.dart';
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

class LocalInstanceUpdateResult {
  const LocalInstanceUpdateResult({
    required this.profile,
    required this.snapshot,
    required this.wasRunning,
  });

  final InstanceProfile profile;
  final SourceSnapshot snapshot;
  final bool wasRunning;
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
  final LocalInstanceRuntimeContract? instanceRuntime;
  final LocalBootstrap _bootstrap;
  final Future<LocalDirectories> Function(LocalStorageSettings settings)
  _directoriesResolver;
  final Future<int> Function() _portAllocator;
  final String Function() _idGenerator;
  final bool _isWindows;

  LocalInstanceRuntimeContract get _runtime =>
      instanceRuntime ??
      (_lazyInstanceRuntime ??= usesAndroidLocalRuntime
          ? AndroidLocalInstanceRuntime()
          : LocalInstanceRuntime(bootstrap: _bootstrap, isWindows: _isWindows));
  LocalInstanceRuntimeContract? _lazyInstanceRuntime;

  Future<LocalInstanceCreation> createInstance({
    String? instanceId,
    required String name,
    required String tag,
    required String pythonSelection,
    int? port,
    String? instanceDir,
    LocalDeploymentProgressCallback? onProgress,
  }) async {
    if (!localInstancesSupported) {
      throw const LocalInstanceException('当前版本或平台不支持本地 OlivOS 实例');
    }
    final tracker = LocalDeploymentProgressTracker(
      steps: const [LocalDeploymentStep.downloadSource],
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(LocalDeploymentStep.downloadSource, detail: tag.trim());
    try {
      final localStorage = await _settingsStore.loadLocalStorageSettings();
      final network = await _settingsStore.loadNetworkSettings();
      final directories = await _directoriesResolver(localStorage);
      if (usesAndroidLocalRuntime &&
          !androidVerifiedTags.contains(tag.trim())) {
        throw LocalInstanceException(
          'Android 完整版仅支持已验证的版本 tag：${androidVerifiedTags.join(', ')}',
        );
      }
      final snapshot = await _sourceRepository.ensureSnapshot(
        tag: tag,
        directories: directories,
        network: network,
        progress: tracker,
      );
      tracker.complete(
        LocalDeploymentStep.downloadSource,
        detail: snapshot.tag,
      );
      final requestedId = instanceId?.trim();
      final id = requestedId != null && requestedId.isNotEmpty
          ? requestedId
          : _idGenerator();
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
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
  }

  /// Whether starting [profile] still needs to deploy the Python environment.
  Future<bool> requiresDeployment(InstanceProfile profile) async {
    final config = profile.local;
    if (config == null) return false;
    if (!localInstancesSupported || usesAndroidLocalRuntime) return false;
    final paths = LocalInstancePaths(config);
    final venvPython = File(paths.pythonExecutable(isWindows: _isWindows));
    if (!await venvPython.exists()) return true;
    final marker = File(p.join(paths.venvDirectory, '.deps.json'));
    if (!await marker.exists()) return true;
    return false;
  }

  List<LocalDeploymentStep> _desktopDeploymentSteps(
    LocalInstanceConfig config,
  ) {
    final selection = config.python.trim().isEmpty
        ? managedPythonTag(LocalRuntimeManager.defaultManagedPython)
        : config.python.trim();
    final managedVersion = managedPythonVersion(selection);
    return <LocalDeploymentStep>[
      LocalDeploymentStep.downloadSource,
      LocalDeploymentStep.prepareUv,
      if (managedVersion != null) LocalDeploymentStep.downloadPython,
      LocalDeploymentStep.createVenv,
      LocalDeploymentStep.installDependencies,
      LocalDeploymentStep.startInstance,
    ];
  }

  /// Prepares the venv and starts [profile] (must be a local instance).
  Future<void> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
  }) async {
    final config = profile.local;
    if (config == null) {
      throw const LocalInstanceException('实例缺少本地配置');
    }
    final tracker = LocalDeploymentProgressTracker(
      steps: usesAndroidLocalRuntime
          ? const [LocalDeploymentStep.startInstance]
          : _desktopDeploymentSteps(config),
      onProgress: onProgress ?? (_) {},
    );
    if (usesAndroidLocalRuntime) {
      tracker.start(
        LocalDeploymentStep.startInstance,
        detail: 'http://127.0.0.1:${config.port}',
      );
      try {
        final localStorage = await _settingsStore.loadLocalStorageSettings();
        final network = await _settingsStore.loadNetworkSettings();
        final directories = await _directoriesResolver(localStorage);
        await _runtime.start(
          profile: profile,
          pythonExecutable: '',
          directories: directories,
          network: network,
          password: password,
          language: language,
        );
        tracker.complete(LocalDeploymentStep.startInstance);
      } catch (error) {
        tracker.failActive(detail: '$error');
        rethrow;
      }
      return;
    }
    tracker.complete(LocalDeploymentStep.downloadSource, detail: config.tag);
    try {
      final localStorage = await _settingsStore.loadLocalStorageSettings();
      final network = await _settingsStore.loadNetworkSettings();
      final directories = await _directoriesResolver(localStorage);
      final paths = LocalInstancePaths(config);
      final pythonExecutable = await _runtimeManager.prepareEnvironment(
        paths: paths,
        config: config,
        directories: directories,
        network: network,
        progress: tracker,
      );
      tracker.start(
        LocalDeploymentStep.startInstance,
        detail: 'http://127.0.0.1:${config.port}',
      );
      await _runtime.start(
        profile: profile,
        pythonExecutable: pythonExecutable,
        directories: directories,
        network: network,
        password: password,
        language: language,
      );
      tracker.complete(LocalDeploymentStep.startInstance);
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
  }

  Future<
    ({
      LocalInstanceConfig config,
      LocalInstancePaths paths,
      LocalDirectories directories,
      NetworkSettings network,
    })
  >
  _localContext(InstanceProfile profile) async {
    final config = profile.local;
    if (config == null) {
      throw const LocalInstanceException('实例缺少本地配置');
    }
    final localStorage = await _settingsStore.loadLocalStorageSettings();
    final network = await _settingsStore.loadNetworkSettings();
    final directories = await _directoriesResolver(localStorage);
    return (
      config: config,
      paths: LocalInstancePaths(config),
      directories: directories,
      network: network,
    );
  }

  void _ensureDesktopEnvironment() {
    if (usesAndroidLocalRuntime) {
      throw const LocalInstanceException(
        'Android 本地实例使用内置固定依赖环境，不支持修改 Python 环境',
      );
    }
  }

  Future<List<LocalPackageInfo>> listPackages(InstanceProfile profile) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    return _runtimeManager.listPackages(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
    );
  }

  Future<String> exportRequirements(InstanceProfile profile) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    return _runtimeManager.exportRequirements(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
    );
  }

  Future<void> installPackage(InstanceProfile profile, String specifier) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    await _runtimeManager.installPackage(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
      specifier: specifier,
    );
  }

  Future<void> upgradePackage(InstanceProfile profile, String specifier) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    await _runtimeManager.upgradePackage(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
      specifier: specifier,
    );
  }

  Future<void> uninstallPackage(InstanceProfile profile, String package) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    await _runtimeManager.uninstallPackage(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
      package: package,
    );
  }

  Future<int> venvSizeBytes(InstanceProfile profile) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    return directorySizeBytes(Directory(context.paths.venvDirectory));
  }

  Future<void> rebuildEnvironment(
    InstanceProfile profile, {
    LocalDeploymentProgressCallback? onProgress,
  }) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    final steps = _desktopDeploymentSteps(context.config)
        .where((step) => step != LocalDeploymentStep.startInstance)
        .toList();
    final tracker = LocalDeploymentProgressTracker(
      steps: steps,
      onProgress: onProgress ?? (_) {},
    );
    final venvDirectory = Directory(context.paths.venvDirectory);
    if (await venvDirectory.exists()) {
      await venvDirectory.delete(recursive: true);
    }
    try {
      await _runtimeManager.prepareEnvironment(
        paths: context.paths,
        config: context.config,
        directories: context.directories,
        network: context.network,
        forceDependencies: true,
        progress: tracker,
      );
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
  }

  Future<LocalInstanceUpdateResult> updateInstanceSource({
    required InstanceProfile profile,
    required String tag,
    String? pythonSelection,
    LocalDeploymentProgressCallback? onProgress,
  }) async {
    _ensureDesktopEnvironment();
    final context = await _localContext(profile);
    final requestedPython = pythonSelection?.trim();
    final newPython = requestedPython != null && requestedPython.isNotEmpty
        ? requestedPython
        : context.config.python;
    final plannedConfig = context.config.copyWith(python: newPython);
    final steps = _desktopDeploymentSteps(plannedConfig)
        .where((step) => step != LocalDeploymentStep.startInstance)
        .toList();
    final tracker = LocalDeploymentProgressTracker(
      steps: steps,
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(LocalDeploymentStep.downloadSource, detail: tag.trim());
    try {
      final state = _runtime.stateOf(profile.id);
      final wasRunning = state.isRunning;
      if (state.isRunning || state.isTransitioning) {
        await _runtime.stop(profile.id);
      }
      final snapshot = await _sourceRepository.ensureSnapshot(
        tag: tag,
        directories: context.directories,
        network: context.network,
        progress: tracker,
      );
      tracker.complete(
        LocalDeploymentStep.downloadSource,
        detail: snapshot.tag,
      );
      final newConfig = context.config.copyWith(
        tag: snapshot.tag,
        sourceDir: snapshot.directory,
        python: newPython,
      );
      final newProfile = profile.copyWith(local: newConfig);
      final paths = LocalInstancePaths(newConfig);
      if (newConfig.python != context.config.python) {
        final venvDirectory = Directory(paths.venvDirectory);
        if (await venvDirectory.exists()) {
          await venvDirectory.delete(recursive: true);
        }
      }
      await _runtimeManager.prepareEnvironment(
        paths: paths,
        config: newConfig,
        directories: context.directories,
        network: context.network,
        forceDependencies: true,
        progress: tracker,
      );
      return LocalInstanceUpdateResult(
        profile: newProfile,
        snapshot: snapshot,
        wasRunning: wasRunning,
      );
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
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
