import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../core/platform_capabilities.dart';
import '../core/source_version.dart';
import '../core/url_utils.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import '../models/local_storage_settings.dart';
import '../models/network_settings.dart';
import 'android_local_instance_runtime.dart';
import 'instance_store.dart';
import 'local_bootstrap.dart';
import 'local_data_archive.dart';
import 'local_environment.dart';
import 'local_instance_runtime.dart';
import 'local_operation_cancellation.dart';
import 'local_runtime.dart';
import 'local_webui_auth.dart';
import 'local_webui_config.dart';
import 'release_assets.dart';
import 'settings_store.dart';
import 'source_repository.dart';

class LocalInstanceCreation {
  const LocalInstanceCreation({
    required this.profile,
    required this.password,
    this.snapshot,
    this.releaseExecutable,
  });

  final InstanceProfile profile;
  final String password;
  final SourceSnapshot? snapshot;
  final ReleaseExecutableInfo? releaseExecutable;
}

class LocalInstanceUpdateResult {
  const LocalInstanceUpdateResult({
    required this.profile,
    this.snapshot,
    this.releaseExecutable,
    required this.wasRunning,
    this.unchanged = false,
  });

  final InstanceProfile profile;
  final SourceSnapshot? snapshot;
  final ReleaseExecutableInfo? releaseExecutable;
  final bool wasRunning;

  /// True when the requested version is already installed and nothing changed.
  final bool unchanged;
}

/// High-level orchestration for creating and running local OlivOS instances.
class LocalInstanceService {
  LocalInstanceService({
    SettingsStore? settingsStore,
    InstanceStore? instanceStore,
    SourceRepository? sourceRepository,
    LocalRuntimeManager? runtimeManager,
    ReleaseAssetRepository? releaseAssetRepository,
    LocalInstanceDataArchive? dataArchive,
    LocalWebUiConfigStore? webUiConfigStore,
    this.instanceRuntime,
    LocalBootstrap? bootstrap,
    Future<LocalDirectories> Function(LocalStorageSettings settings)?
    directoriesResolver,
    this.portAllocator,
    String Function()? idGenerator,
    bool? isWindows,
    this.androidRuntimeOverride,
  }) : _settingsStore = settingsStore ?? SettingsStore(),
       _configuredInstanceStore = instanceStore,
       _sourceRepository = sourceRepository ?? SourceRepository(),
       _runtimeManager = runtimeManager ?? LocalRuntimeManager(),
       _releaseAssets = releaseAssetRepository ?? ReleaseAssetRepository(),
       _dataArchive = dataArchive ?? const LocalInstanceDataArchive(),
       _webUiConfig = webUiConfigStore ?? const LocalWebUiConfigStore(),
       _bootstrap = bootstrap ?? LocalBootstrap(),
       _directoriesResolver = directoriesResolver ?? LocalDirectories.resolve,
       _idGenerator = idGenerator ?? const Uuid().v4,
       _isWindows = isWindows ?? Platform.isWindows;

  final SettingsStore _settingsStore;
  final InstanceStore? _configuredInstanceStore;
  InstanceStore? _lazyInstanceStore;
  final SourceRepository _sourceRepository;
  final LocalRuntimeManager _runtimeManager;
  final ReleaseAssetRepository _releaseAssets;
  final LocalInstanceDataArchive _dataArchive;
  final LocalWebUiConfigStore _webUiConfig;
  final LocalInstanceRuntimeContract? instanceRuntime;
  final LocalBootstrap _bootstrap;
  final Future<LocalDirectories> Function(LocalStorageSettings settings)
  _directoriesResolver;
  final Future<int> Function()? portAllocator;
  final String Function() _idGenerator;
  final bool _isWindows;
  final bool? androidRuntimeOverride;

  bool get _usesAndroidLocalRuntime =>
      androidRuntimeOverride ?? usesAndroidLocalRuntime;

  LocalInstanceRuntimeContract get _runtime =>
      instanceRuntime ??
      (_lazyInstanceRuntime ??= _usesAndroidLocalRuntime
          ? AndroidLocalInstanceRuntime()
          : LocalInstanceRuntime(bootstrap: _bootstrap, isWindows: _isWindows));
  LocalInstanceRuntimeContract? _lazyInstanceRuntime;
  final Map<String, LocalOperationCancellation> _instanceOperations = {};
  final Map<String, Future<void>> _instanceOperationFutures = {};
  final List<_QueuedLocalStart> _startQueue = [];
  bool _startWorkerActive = false;
  bool _autoStartClaimed = false;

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
    cancellation?.throwIfCancelled();
    if (!localInstancesSupported) {
      throw const LocalInstanceException('当前版本或平台不支持本地 OlivOS 实例');
    }
    if (runtimeMode == LocalRuntimeMode.release && isRollingVersionTag(tag)) {
      throw const LocalInstanceException('main 分支滚动版本仅支持源码运行方式');
    }
    if (runtimeMode == LocalRuntimeMode.release &&
        !localReleaseAssetsSupported) {
      throw const LocalInstanceException('当前平台不支持发布成品运行方式');
    }
    final step = runtimeMode == LocalRuntimeMode.release
        ? LocalDeploymentStep.downloadRelease
        : LocalDeploymentStep.downloadSource;
    final tracker = LocalDeploymentProgressTracker(
      steps: [step],
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(step, detail: tag.trim());
    try {
      cancellation?.throwIfCancelled();
      final localStorage = await _settingsStore.loadLocalStorageSettings();
      final network = await _settingsStore.loadNetworkSettings();
      final directories = await _directoriesResolver(localStorage);
      cancellation?.throwIfCancelled();
      final requestedId = instanceId?.trim();
      final id = requestedId != null && requestedId.isNotEmpty
          ? requestedId
          : _idGenerator();
      final chosenPort = await _allocateLocalPort(requestedPort: port);
      final selectedInstanceDir =
          !_usesAndroidLocalRuntime &&
              instanceDir != null &&
              instanceDir.trim().isNotEmpty
          ? instanceDir.trim()
          : directories.instanceDirectory(id).path;
      final selectedPython = pythonSelection.trim().isEmpty
          ? LocalInstanceConfig.defaultPython
          : pythonSelection.trim();
      if (runtimeMode == LocalRuntimeMode.release) {
        final baseConfig = LocalInstanceConfig(
          tag: tag.trim(),
          sourceDir: '',
          instanceDir: selectedInstanceDir,
          port: chosenPort,
          python: selectedPython,
          runtimeMode: LocalRuntimeMode.release,
        );
        final executable = await _releaseAssets.ensureExecutable(
          tag: tag.trim(),
          paths: LocalInstancePaths(baseConfig),
          directories: directories,
          network: network,
          progress: tracker,
          cancellation: cancellation,
        );
        cancellation?.throwIfCancelled();
        final config = baseConfig.copyWith(
          tag: executable.tag,
          executablePath: executable.executablePath,
        );
        await _webUiConfig.writePort(LocalInstancePaths(config), chosenPort);
        final profile = InstanceProfile(
          id: id,
          name: name.trim().isEmpty ? 'OlivOS ${executable.tag}' : name.trim(),
          baseUrl: 'http://127.0.0.1:$chosenPort',
          autoLogin: true,
          kind: InstanceKind.local,
          local: config,
        );
        return LocalInstanceCreation(
          profile: profile,
          password: LocalBootstrap.generatePassword(),
          releaseExecutable: executable,
        );
      }
      final snapshot = await _sourceRepository.ensureSnapshot(
        tag: tag,
        directories: directories,
        network: network,
        progress: tracker,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      tracker.complete(
        LocalDeploymentStep.downloadSource,
        detail: snapshot.tag,
      );
      final config = LocalInstanceConfig(
        tag: snapshot.tag,
        commitSha: snapshot.tag == rollingVersionId ? snapshot.commitSha : null,
        sourceDir: snapshot.directory,
        instanceDir: selectedInstanceDir,
        port: chosenPort,
        python: selectedPython,
      );
      await _webUiConfig.writePort(LocalInstancePaths(config), chosenPort);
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
    } on LocalInstanceCancelledException {
      tracker.failActive(detail: '已取消');
      rethrow;
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
  }

  /// Whether starting [profile] still needs to deploy missing runtime files.
  Future<bool> requiresDeployment(InstanceProfile profile) async {
    final config = profile.local;
    if (config == null) return false;
    if (!localInstancesSupported || _usesAndroidLocalRuntime) return false;
    final paths = LocalInstancePaths(config);
    if (config.isRelease) {
      final executablePath =
          config.executablePath ??
          paths.releaseExecutablePath(isWindows: _isWindows);
      if (!await File(executablePath).exists()) return true;
      try {
        final metadataFile = File(paths.releaseMetadataPath);
        if (!await metadataFile.exists()) return true;
        final decoded = jsonDecode(await metadataFile.readAsString());
        if (decoded is! Map) return true;
        return decoded['tag'] != config.tag;
      } catch (_) {
        return true;
      }
    }
    final venvPython = File(paths.pythonExecutable(isWindows: _isWindows));
    if (!await venvPython.exists()) return true;
    final marker = File(p.join(paths.venvDirectory, '.deps.json'));
    if (!await marker.exists()) return true;
    return false;
  }

  List<LocalDeploymentStep> _desktopDeploymentSteps(
    LocalInstanceConfig config,
  ) {
    if (config.isRelease) {
      return const <LocalDeploymentStep>[
        LocalDeploymentStep.downloadRelease,
        LocalDeploymentStep.startInstance,
      ];
    }
    final selection = config.python.trim().isEmpty
        ? managedPythonTag(LocalRuntimeManager.defaultManagedPython)
        : config.python.trim();
    final managedVersion = managedPythonVersion(selection);
    final managedPypy = managedPypyVersion(selection);
    return <LocalDeploymentStep>[
      LocalDeploymentStep.downloadSource,
      LocalDeploymentStep.prepareUv,
      if (managedVersion != null || managedPypy != null)
        LocalDeploymentStep.downloadPython,
      LocalDeploymentStep.createVenv,
      LocalDeploymentStep.installDependencies,
      LocalDeploymentStep.startInstance,
    ];
  }

  /// Whether this service process already consumed the app-launch auto-start
  /// trigger. Only the first window connected to the shared service wins.
  Future<bool> claimAutoStart() async {
    if (_autoStartClaimed) return false;
    _autoStartClaimed = true;
    return true;
  }

  /// Starts [profile], queueing behind any other instance that is still
  /// starting. Queued instances report the `waiting` state until their turn.
  Future<InstanceProfile> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final config = profile.local;
    if (config == null) {
      throw const LocalInstanceException('实例缺少本地配置');
    }
    if (config.isRelease && isRollingVersionTag(config.tag)) {
      throw const LocalInstanceException('main 分支滚动版本仅支持源码运行方式');
    }
    final current = _runtime.stateOf(profile.id);
    if (_instanceOperations.containsKey(profile.id) ||
        current.isRunning ||
        current.isTransitioning) {
      throw LocalInstanceException('Instance ${profile.id} is already running');
    }
    final operationCancellation = cancellation ?? LocalOperationCancellation();
    final request = _QueuedLocalStart(
      profile: profile,
      password: password,
      language: language,
      onProgress: onProgress,
      cancellation: operationCancellation,
    );
    _instanceOperations[profile.id] = operationCancellation;
    _instanceOperationFutures[profile.id] = request.completer.future;
    _startQueue.add(request);
    if (_startWorkerActive) {
      _runtime.markWaiting(profile.id);
    } else {
      _startWorkerActive = true;
      unawaited(_drainStartQueue());
    }
    try {
      return await request.completer.future;
    } finally {
      if (identical(_instanceOperations[profile.id], operationCancellation)) {
        _instanceOperations.remove(profile.id);
        _instanceOperationFutures.remove(profile.id);
      }
    }
  }

  Future<void> _drainStartQueue() async {
    try {
      while (_startQueue.isNotEmpty) {
        final request = _startQueue.removeAt(0);
        if (request.cancellation.isCancelled) {
          try {
            await _runtime.stop(request.profile.id);
          } catch (_) {
            // Best-effort state reset for a cancelled queued instance.
          }
          if (!request.completer.isCompleted) {
            request.completer.completeError(
              const LocalInstanceCancelledException(),
            );
          }
          continue;
        }
        try {
          final updated = await _runStartInstance(
            profile: request.profile,
            password: request.password,
            language: request.language,
            onProgress: request.onProgress,
            cancellation: request.cancellation,
          );
          if (!request.completer.isCompleted) {
            request.completer.complete(updated);
          }
        } on LocalInstanceCancelledException {
          if (!request.completer.isCompleted) {
            request.completer.completeError(
              const LocalInstanceCancelledException(),
            );
          }
        } catch (error, stackTrace) {
          if (!request.completer.isCompleted) {
            request.completer.completeError(error, stackTrace);
          }
        }
      }
    } finally {
      _startWorkerActive = false;
    }
  }

  Future<InstanceProfile> _runStartInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final operationCancellation = cancellation ?? LocalOperationCancellation();
    final initialConfig = profile.local;
    if (initialConfig == null) {
      throw const LocalInstanceException('实例缺少本地配置');
    }
    if (initialConfig.isRelease && isRollingVersionTag(initialConfig.tag)) {
      throw const LocalInstanceException('main 分支滚动版本仅支持源码运行方式');
    }
    var effectiveProfile = profile;
    final tracker = LocalDeploymentProgressTracker(
      steps: _usesAndroidLocalRuntime
          ? const [LocalDeploymentStep.startInstance]
          : _desktopDeploymentSteps(initialConfig),
      onProgress: onProgress ?? (_) {},
    );
    try {
      operationCancellation.throwIfCancelled();
      effectiveProfile = await _alignLocalWebUiProfile(profile);
      operationCancellation.throwIfCancelled();
      final config = effectiveProfile.local!;
      final trimmedLanguage = language?.trim();
      if (trimmedLanguage != null && trimmedLanguage.isNotEmpty) {
        await _webUiConfig.writeLanguage(
          LocalInstancePaths(config),
          trimmedLanguage,
        );
      }
      operationCancellation.throwIfCancelled();
      if (_usesAndroidLocalRuntime) {
        tracker.start(
          LocalDeploymentStep.startInstance,
          detail: 'http://127.0.0.1:${config.port}',
        );
        final localStorage = await _settingsStore.loadLocalStorageSettings();
        final network = await _settingsStore.loadNetworkSettings();
        final directories = await _directoriesResolver(localStorage);
        operationCancellation.throwIfCancelled();
        await _runtime.start(
          profile: effectiveProfile,
          pythonExecutable: '',
          directories: directories,
          network: network,
          password: password,
          language: language,
          cancellation: operationCancellation,
        );
        tracker.complete(LocalDeploymentStep.startInstance);
        return effectiveProfile;
      }

      final localStorage = await _settingsStore.loadLocalStorageSettings();
      final network = await _settingsStore.loadNetworkSettings();
      final directories = await _directoriesResolver(localStorage);
      final paths = LocalInstancePaths(config);
      operationCancellation.throwIfCancelled();
      if (config.isRelease) {
        tracker.start(LocalDeploymentStep.downloadRelease, detail: config.tag);
        final executable = await _releaseAssets.ensureExecutable(
          tag: config.tag,
          paths: paths,
          directories: directories,
          network: network,
          progress: tracker,
          cancellation: operationCancellation,
        );
        operationCancellation.throwIfCancelled();
        final effectiveConfig = config.copyWith(
          executablePath: executable.executablePath,
        );
        effectiveProfile = effectiveProfile.copyWith(local: effectiveConfig);
        tracker.start(
          LocalDeploymentStep.startInstance,
          detail: 'http://127.0.0.1:${config.port}',
        );
        await _runtime.start(
          profile: effectiveProfile,
          pythonExecutable: '',
          directories: directories,
          network: network,
          password: password,
          language: language,
          cancellation: operationCancellation,
        );
        tracker.complete(LocalDeploymentStep.startInstance);
        return effectiveProfile;
      }
      tracker.complete(LocalDeploymentStep.downloadSource, detail: config.tag);
      _runtime.markPreparing(effectiveProfile.id);
      final pythonExecutable = await _runtimeManager.prepareEnvironment(
        paths: paths,
        config: config,
        directories: directories,
        network: network,
        progress: tracker,
        cancellation: operationCancellation,
      );
      operationCancellation.throwIfCancelled();
      tracker.start(
        LocalDeploymentStep.startInstance,
        detail: 'http://127.0.0.1:${config.port}',
      );
      await _runtime.start(
        profile: effectiveProfile,
        pythonExecutable: pythonExecutable,
        directories: directories,
        network: network,
        password: password,
        language: language,
        cancellation: operationCancellation,
      );
      tracker.complete(LocalDeploymentStep.startInstance);
      return effectiveProfile;
    } on LocalInstanceCancelledException {
      if (!_usesAndroidLocalRuntime) {
        try {
          await _runtime.stop(effectiveProfile.id);
        } catch (_) {
          // Best-effort state cleanup.
        }
      }
      tracker.failActive(detail: '已取消');
      rethrow;
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
  }

  /// Aligns the WebUI endpoint with the instance's `config.json` before a
  /// queued start and resolves port collisions against other local instances.
  ///
  /// The check runs inside the start queue so two instances started in quick
  /// succession cannot both claim the same port before either has bound it.
  Future<InstanceProfile> _alignLocalWebUiProfile(
    InstanceProfile profile,
  ) async {
    final config = profile.local;
    if (config == null) return profile;
    final paths = LocalInstancePaths(config);
    LocalWebUiConfig webUi;
    try {
      webUi = await _webUiConfig.read(paths);
    } catch (_) {
      webUi = LocalWebUiConfig(
        host: LocalWebUiConfig.defaultHost,
        port: config.port,
        hasExplicitPort: true,
      );
    }
    List<InstanceProfile> profiles;
    try {
      profiles = await _profilesStore.loadProfiles();
    } catch (_) {
      profiles = const <InstanceProfile>[];
    }
    final others = <({InstanceProfile profile, LocalWebUiConfig config})>[];
    for (final other in profiles) {
      final otherConfig = other.local;
      if (other.id == profile.id || !other.isLocal || otherConfig == null) {
        continue;
      }
      LocalWebUiConfig otherWebUi;
      try {
        otherWebUi = await _webUiConfig.read(LocalInstancePaths(otherConfig));
      } catch (_) {
        otherWebUi = LocalWebUiConfig(
          host: LocalWebUiConfig.defaultHost,
          port: otherConfig.port,
          hasExplicitPort: true,
        );
      }
      others.add((profile: other, config: otherWebUi));
    }
    bool isActive(InstanceProfile other) {
      final state = _runtime.stateOf(other.id);
      return state.isRunning || state.isTransitioning;
    }

    final samePort = others
        .where((entry) => entry.config.port == webUi.port)
        .toList();
    final occupiedByActiveOther = samePort.any(
      (entry) => isActive(entry.profile),
    );
    var portAvailable = false;
    if (!occupiedByActiveOther) {
      try {
        portAvailable = await _webUiConfig.isPortAvailable(
          webUi.host,
          webUi.port,
        );
      } catch (_) {
        portAvailable = false;
      }
    }
    var effectivePort = webUi.port;
    final profileUpdates = <String, InstanceProfile>{};
    if (!portAvailable) {
      effectivePort = await findAvailablePortForHost(
        host: webUi.host,
        excludePorts: {
          for (final entry in others) entry.config.port,
          webUi.port,
        },
      );
      await _webUiConfig.writePort(paths, effectivePort);
    } else if (samePort.isNotEmpty) {
      final usedPorts = <int>{
        for (final entry in others) entry.config.port,
        webUi.port,
      };
      for (final entry in samePort) {
        if (isActive(entry.profile)) continue;
        final newPort = await findAvailablePortForHost(
          host: entry.config.host,
          excludePorts: usedPorts,
        );
        usedPorts.add(newPort);
        await _webUiConfig.writePort(
          LocalInstancePaths(entry.profile.local!),
          newPort,
        );
        profileUpdates[entry.profile.id] = entry.profile.copyWith(
          baseUrl: replaceBaseUrlPort(entry.profile.baseUrl, newPort),
          local: entry.profile.local!.copyWith(port: newPort),
        );
      }
    }

    var updated = profile;
    final uri = Uri.tryParse(profile.baseUrl);
    final baseUrlPort = uri != null && uri.hasPort ? uri.port : null;
    if (config.port != effectivePort || baseUrlPort != effectivePort) {
      updated = profile.copyWith(
        baseUrl: replaceBaseUrlPort(profile.baseUrl, effectivePort),
        local: config.copyWith(port: effectivePort),
      );
      profileUpdates[profile.id] = updated;
    }
    if (profileUpdates.isNotEmpty) {
      var changed = false;
      final next = <InstanceProfile>[];
      for (final item in profiles) {
        final replaced = profileUpdates[item.id];
        if (replaced != null) {
          next.add(replaced);
          changed = true;
        } else {
          next.add(item);
        }
      }
      if (changed) {
        try {
          await _profilesStore.saveProfiles(next);
        } catch (_) {
          // Best-effort persistence; the aligned endpoint is still used.
        }
      }
    }
    return updated;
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

  void _ensureDesktopEnvironment([InstanceProfile? profile]) {
    if (_usesAndroidLocalRuntime) {
      throw const LocalInstanceException(
        'Android 本地实例使用内置固定依赖环境，不支持修改 Python 环境',
      );
    }
    if (profile?.local?.isRelease == true) {
      throw const LocalInstanceException('发布成品模式不支持包管理或环境修改');
    }
  }

  Future<List<LocalPackageInfo>> listPackages(InstanceProfile profile) async {
    _ensureDesktopEnvironment(profile);
    final context = await _localContext(profile);
    return _runtimeManager.listPackages(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
    );
  }

  Future<String> exportRequirements(InstanceProfile profile) async {
    _ensureDesktopEnvironment(profile);
    final context = await _localContext(profile);
    return _runtimeManager.exportRequirements(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
    );
  }

  Future<void> installPackage(InstanceProfile profile, String specifier) async {
    _ensureDesktopEnvironment(profile);
    final context = await _localContext(profile);
    await _runtimeManager.installPackage(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
      specifier: specifier,
    );
  }

  Future<void> upgradePackage(InstanceProfile profile, String specifier) async {
    _ensureDesktopEnvironment(profile);
    final context = await _localContext(profile);
    await _runtimeManager.upgradePackage(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
      specifier: specifier,
    );
  }

  Future<void> uninstallPackage(InstanceProfile profile, String package) async {
    _ensureDesktopEnvironment(profile);
    final context = await _localContext(profile);
    await _runtimeManager.uninstallPackage(
      paths: context.paths,
      directories: context.directories,
      network: context.network,
      package: package,
    );
  }

  Future<int> venvSizeBytes(InstanceProfile profile) async {
    _ensureDesktopEnvironment(profile);
    final context = await _localContext(profile);
    return directorySizeBytes(Directory(context.paths.venvDirectory));
  }

  Future<void> rebuildEnvironment(
    InstanceProfile profile, {
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    _ensureDesktopEnvironment(profile);
    final context = await _localContext(profile);
    cancellation?.throwIfCancelled();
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
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
    } on LocalInstanceCancelledException {
      tracker.failActive(detail: '已取消');
      rethrow;
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
  }

  Future<LocalInstanceUpdateResult> updateInstanceSource({
    required InstanceProfile profile,
    required String tag,
    String? pythonSelection,
    LocalRuntimeMode? runtimeMode,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final context = await _localContext(profile);
    cancellation?.throwIfCancelled();
    final isAndroidRuntime = _usesAndroidLocalRuntime;
    if (isAndroidRuntime && runtimeMode == LocalRuntimeMode.release) {
      throw const LocalInstanceException('Android 完整版仅支持源码方式运行本地实例');
    }
    final targetMode = isAndroidRuntime
        ? LocalRuntimeMode.source
        : (runtimeMode ?? context.config.runtimeMode);
    final trimmedTag = tag.trim();
    if (trimmedTag.isEmpty) {
      throw const LocalInstanceException('版本 tag 不能为空');
    }
    final isRollingRequest = isRollingVersionTag(trimmedTag);
    if (targetMode == LocalRuntimeMode.release && isRollingRequest) {
      throw const LocalInstanceException('main 分支滚动版本仅支持源码运行方式');
    }
    if (targetMode == LocalRuntimeMode.release &&
        !localReleaseAssetsSupported) {
      throw const LocalInstanceException('当前平台不支持发布成品运行方式');
    }
    final requestedPython = pythonSelection?.trim();
    final newPython = isAndroidRuntime
        ? context.config.python
        : (requestedPython != null && requestedPython.isNotEmpty
              ? requestedPython
              : (context.config.python.trim().isEmpty
                    ? LocalInstanceConfig.defaultPython
                    : context.config.python));
    final plannedStepsConfig = context.config.copyWith(
      runtimeMode: targetMode,
      python: targetMode == LocalRuntimeMode.source
          ? newPython
          : context.config.python,
    );
    final steps = isAndroidRuntime
        ? const <LocalDeploymentStep>[LocalDeploymentStep.downloadSource]
        : targetMode == LocalRuntimeMode.release
        ? const <LocalDeploymentStep>[LocalDeploymentStep.downloadRelease]
        : _desktopDeploymentSteps(plannedStepsConfig)
              .where((step) => step != LocalDeploymentStep.startInstance)
              .toList();
    final tracker = LocalDeploymentProgressTracker(
      steps: steps,
      onProgress: onProgress ?? (_) {},
    );
    final initialStep = targetMode == LocalRuntimeMode.release
        ? LocalDeploymentStep.downloadRelease
        : LocalDeploymentStep.downloadSource;
    tracker.start(initialStep, detail: trimmedTag);
    try {
      final state = _runtime.stateOf(profile.id);
      final wasRunning = state.isRunning;
      SourceBranchHead? rollingHead;
      if (isRollingRequest) {
        rollingHead = await _sourceRepository.getBranchHead(
          branch: rollingBranchName,
          network: context.network,
          cancellation: cancellation,
        );
        cancellation?.throwIfCancelled();
        final sameCommit =
            context.config.isRollingVersion &&
            context.config.commitSha == rollingHead.commitSha;
        final pythonChanged = newPython != context.config.python;
        final modeChanged = context.config.isRelease;
        if (sameCommit && !pythonChanged && !modeChanged) {
          tracker.complete(
            LocalDeploymentStep.downloadSource,
            detail: rollingHead.shortSha,
          );
          return LocalInstanceUpdateResult(
            profile: profile,
            wasRunning: wasRunning,
            unchanged: true,
          );
        }
      }
      if (targetMode == LocalRuntimeMode.release) {
        final targetBaseConfig = context.config.copyWith(
          runtimeMode: LocalRuntimeMode.release,
          tag: trimmedTag,
          sourceDir: '',
          executablePath: null,
          commitSha: null,
        );
        final executable = await _releaseAssets.ensureExecutable(
          tag: trimmedTag,
          paths: LocalInstancePaths(targetBaseConfig),
          directories: context.directories,
          network: context.network,
          progress: tracker,
          cancellation: cancellation,
          beforeInstall: () async {
            final current = _runtime.stateOf(profile.id);
            if (current.isRunning || current.isTransitioning) {
              await stopInstance(profile.id);
            }
          },
        );
        cancellation?.throwIfCancelled();
        final current = _runtime.stateOf(profile.id);
        if (current.isRunning || current.isTransitioning) {
          await stopInstance(profile.id);
        }
        final newConfig = context.config.copyWith(
          runtimeMode: LocalRuntimeMode.release,
          tag: executable.tag,
          sourceDir: '',
          executablePath: executable.executablePath,
          commitSha: null,
        );
        final newProfile = profile.copyWith(local: newConfig);
        if (!context.config.isRelease) {
          await _deletePath(context.paths.venvDirectory);
          await _deletePath(context.paths.bootstrapScriptPath);
        }
        return LocalInstanceUpdateResult(
          profile: newProfile,
          releaseExecutable: executable,
          wasRunning: wasRunning,
        );
      }

      cancellation?.throwIfCancelled();
      if (state.isRunning || state.isTransitioning) {
        await stopInstance(profile.id);
      }
      cancellation?.throwIfCancelled();
      final snapshot = await _sourceRepository.ensureSnapshot(
        tag: trimmedTag,
        directories: context.directories,
        network: context.network,
        progress: tracker,
        cancellation: cancellation,
        resolvedRollingHead: isRollingRequest ? rollingHead : null,
      );
      cancellation?.throwIfCancelled();
      tracker.complete(
        LocalDeploymentStep.downloadSource,
        detail: snapshot.tag,
      );
      final newConfig = context.config.copyWith(
        runtimeMode: LocalRuntimeMode.source,
        tag: snapshot.tag,
        sourceDir: snapshot.directory,
        commitSha: snapshot.tag == rollingVersionId ? snapshot.commitSha : null,
        python: newPython,
        executablePath: null,
      );
      final newProfile = profile.copyWith(local: newConfig);
      if (isAndroidRuntime) {
        return LocalInstanceUpdateResult(
          profile: newProfile,
          snapshot: snapshot,
          wasRunning: wasRunning,
        );
      }
      final paths = LocalInstancePaths(newConfig);
      if (newConfig.python != context.config.python ||
          context.config.isRelease) {
        await _deletePath(paths.venvDirectory);
      }
      await _runtimeManager.prepareEnvironment(
        paths: paths,
        config: newConfig,
        directories: context.directories,
        network: context.network,
        forceDependencies: true,
        progress: tracker,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      if (context.config.isRelease) {
        await _deletePath(paths.runtimeDirectory);
        await cleanupMeiTempDirectories(paths.dataDirectory);
      }
      return LocalInstanceUpdateResult(
        profile: newProfile,
        snapshot: snapshot,
        wasRunning: wasRunning,
      );
    } on LocalInstanceCancelledException {
      tracker.failActive(detail: '已取消');
      rethrow;
    } catch (error) {
      tracker.failActive(detail: '$error');
      rethrow;
    }
  }

  /// Best-effort cleanup of unreferenced rolling snapshots.
  Future<void> cleanupRollingSnapshots({
    required Iterable<InstanceProfile> profiles,
    String? keepDirectory,
  }) async {
    try {
      final localStorage = await _settingsStore.loadLocalStorageSettings();
      final directories = await _directoriesResolver(localStorage);
      final keep = <String>{};
      for (final profile in profiles) {
        final sourceDir = profile.local?.sourceDir.trim() ?? '';
        if (sourceDir.isNotEmpty) keep.add(sourceDir);
      }
      final trimmedKeepDirectory = keepDirectory?.trim() ?? '';
      if (trimmedKeepDirectory.isNotEmpty) keep.add(trimmedKeepDirectory);
      await _sourceRepository.pruneRollingSnapshots(
        directories: directories,
        keepDirectories: keep,
      );
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  Future<LocalInstanceArchiveInfo> inspectInstanceDataArchive(
    String archivePath, {
    LocalInstanceArchiveLimits limits = const LocalInstanceArchiveLimits(),
  }) async {
    try {
      return await _dataArchive.inspectArchive(
        archivePath: archivePath,
        limits: limits,
      );
    } on LocalInstanceArchiveException catch (error) {
      throw LocalInstanceException(error.message);
    }
  }

  Future<String> exportInstanceData({
    required InstanceProfile profile,
    required String destinationPath,
    String? appVersion,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final config = profile.local;
    if (!profile.isLocal || config == null) {
      throw const LocalInstanceException('只能导出本地实例的运行数据');
    }
    final state = _runtime.stateOf(profile.id);
    if (state.isRunning || state.isTransitioning) {
      throw const LocalInstanceException('请先停止实例再导出运行数据');
    }
    final tracker = LocalDeploymentProgressTracker(
      steps: const [LocalDeploymentStep.exportData],
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(
      LocalDeploymentStep.exportData,
      progress: 0,
      detail: profile.name,
    );
    try {
      final result = await _dataArchive.exportInstanceData(
        profile: profile,
        destinationPath: destinationPath,
        appVersion: appVersion,
        cancellation: cancellation,
        onProgress: (processed, total, bytes, totalBytes, current) {
          final fraction = totalBytes > 0
              ? (bytes / totalBytes).clamp(0.0, 1.0)
              : (total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0);
          tracker.update(
            LocalDeploymentStep.exportData,
            progress: fraction,
            detail: current ?? profile.name,
          );
        },
      );
      cancellation?.throwIfCancelled();
      tracker.complete(
        LocalDeploymentStep.exportData,
        detail: result.destinationPath,
      );
      return result.destinationPath;
    } on LocalInstanceCancelledException {
      tracker.failActive(detail: '已取消');
      rethrow;
    } on LocalInstanceArchiveException catch (error) {
      tracker.fail(LocalDeploymentStep.exportData, detail: error.message);
      throw LocalInstanceException(error.message);
    } catch (error) {
      tracker.fail(LocalDeploymentStep.exportData, detail: '$error');
      throw LocalInstanceException('导出运行数据失败：$error');
    }
  }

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
    cancellation?.throwIfCancelled();
    if (!localInstancesSupported) {
      throw const LocalInstanceException('当前版本或平台不支持本地 OlivOS 实例');
    }
    final LocalInstanceArchiveInfo info;
    try {
      info = await _dataArchive.inspectArchive(archivePath: archivePath);
    } on LocalInstanceArchiveException catch (error) {
      throw LocalInstanceException(error.message);
    }
    final targetMode = runtimeMode ?? info.manifest.runtimeMode;
    if (targetMode == LocalRuntimeMode.release &&
        !localReleaseAssetsSupported) {
      throw const LocalInstanceException('当前平台不支持发布成品运行方式');
    }
    final String chosenSelection;
    if (tag != null) {
      chosenSelection = tag.trim();
    } else {
      final manifestTag = info.manifest.tag.trim();
      final manifestCommit = info.manifest.commitSha?.trim() ?? '';
      chosenSelection =
          manifestTag == rollingVersionId && manifestCommit.isNotEmpty
          ? rollingPinnedSelectionValue(manifestCommit)
          : manifestTag;
    }
    final pinnedCommit = pinnedCommitFromSelection(chosenSelection);
    final chosenTag = pinnedCommit != null ? rollingVersionId : chosenSelection;
    if (chosenTag.isEmpty) {
      throw const LocalInstanceException('请选择 OlivOS 版本');
    }
    if (chosenTag == rollingVersionId &&
        targetMode == LocalRuntimeMode.release) {
      throw const LocalInstanceException('main 分支滚动版本仅支持源码运行方式');
    }
    if (_usesAndroidLocalRuntime && targetMode == LocalRuntimeMode.release) {
      throw const LocalInstanceException('Android 完整版仅支持源码方式运行本地实例');
    }
    if (port != null && (port <= 0 || port > 65535)) {
      throw const LocalInstanceException('端口必须在 1 到 65535 之间');
    }
    final downloadStep = targetMode == LocalRuntimeMode.release
        ? LocalDeploymentStep.downloadRelease
        : LocalDeploymentStep.downloadSource;
    final tracker = LocalDeploymentProgressTracker(
      steps: [LocalDeploymentStep.importData, downloadStep],
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(
      LocalDeploymentStep.importData,
      progress: 0,
      detail: p.basename(archivePath),
    );
    String? stagingPath;
    String? createdInstanceDir;
    var createdTargetDirectory = false;
    var promotedData = false;
    LocalInstancePaths? cleanupPaths;
    try {
      cancellation?.throwIfCancelled();
      final localStorage = await _settingsStore.loadLocalStorageSettings();
      final network = await _settingsStore.loadNetworkSettings();
      final directories = await _directoriesResolver(localStorage);
      cancellation?.throwIfCancelled();
      final requestedId = instanceId?.trim();
      final id = requestedId != null && requestedId.isNotEmpty
          ? requestedId
          : _idGenerator();
      final chosenPort = await _allocateLocalPort(requestedPort: port);
      final selectedInstanceDir =
          !_usesAndroidLocalRuntime &&
              instanceDir != null &&
              instanceDir.trim().isNotEmpty
          ? p.normalize(p.absolute(instanceDir.trim()))
          : directories.instanceDirectory(id).path;
      final targetDirectory = Directory(selectedInstanceDir);
      if (await File(selectedInstanceDir).exists()) {
        throw const LocalInstanceException('目标实例目录不是空目录，请选择新的空目录或恢复默认目录');
      }
      if (await targetDirectory.exists()) {
        final children = await targetDirectory
            .list(followLinks: false)
            .toList();
        if (children.isNotEmpty) {
          throw const LocalInstanceException('目标实例目录不是空目录，请选择新的空目录或恢复默认目录');
        }
      } else {
        await targetDirectory.create(recursive: true);
        createdTargetDirectory = true;
      }
      createdInstanceDir = selectedInstanceDir;
      final selectedPython = pythonSelection?.trim().isNotEmpty == true
          ? pythonSelection!.trim()
          : LocalInstanceConfig.defaultPython;
      final stagingConfig = LocalInstanceConfig(
        tag: chosenTag,
        sourceDir: '',
        instanceDir: selectedInstanceDir,
        port: chosenPort,
        python: selectedPython,
        runtimeMode: targetMode,
      );
      final paths = LocalInstancePaths(stagingConfig);
      cleanupPaths = paths;
      final stagingDir = Directory(
        p.join(
          selectedInstanceDir,
          '.import-$pid-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      stagingPath = stagingDir.path;
      await stagingDir.create(recursive: true);
      await _dataArchive.extractArchiveData(
        archivePath: archivePath,
        destinationDirectory: stagingDir.path,
        cancellation: cancellation,
        onProgress: (processed, total, bytes, totalBytes, current) {
          final fraction = totalBytes > 0
              ? (bytes / totalBytes).clamp(0.0, 1.0)
              : (total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0);
          tracker.update(
            LocalDeploymentStep.importData,
            progress: fraction,
            detail: current ?? p.basename(archivePath),
          );
        },
      );
      cancellation?.throwIfCancelled();
      tracker.complete(
        LocalDeploymentStep.importData,
        detail: '${info.fileCount} files',
      );
      await Directory(paths.dataDirectory).parent.create(recursive: true);
      final existingData = Directory(paths.dataDirectory);
      if (await existingData.exists()) {
        final dataChildren = await existingData
            .list(followLinks: false)
            .toList();
        if (dataChildren.isNotEmpty) {
          throw const LocalInstanceException('目标实例目录不是空目录，请选择新的空目录或恢复默认目录');
        }
        await existingData.delete();
      }
      await stagingDir.rename(paths.dataDirectory);
      stagingPath = null;
      promotedData = true;
      final importedPaths = LocalInstancePaths(stagingConfig);
      LocalWebUiConfig importedWebUi;
      try {
        importedWebUi = await _webUiConfig.read(importedPaths);
      } catch (_) {
        importedWebUi = LocalWebUiConfig(
          host: LocalWebUiConfig.defaultHost,
          port: chosenPort,
          hasExplicitPort: true,
        );
      }
      final resolvedPort = port == null && importedWebUi.hasExplicitPort
          ? importedWebUi.port
          : chosenPort;
      await _webUiConfig.writePort(importedPaths, resolvedPort);
      final instanceTemplate = stagingConfig.copyWith(port: resolvedPort);
      final SourceSnapshot? snapshot;
      final ReleaseExecutableInfo? releaseExecutable;
      final LocalInstanceConfig config;
      if (targetMode == LocalRuntimeMode.release) {
        tracker.start(LocalDeploymentStep.downloadRelease, detail: chosenTag);
        final baseConfig = instanceTemplate.copyWith(
          runtimeMode: LocalRuntimeMode.release,
        );
        final executable = await _releaseAssets.ensureExecutable(
          tag: chosenTag,
          paths: LocalInstancePaths(baseConfig),
          directories: directories,
          network: network,
          progress: tracker,
          cancellation: cancellation,
        );
        cancellation?.throwIfCancelled();
        config = baseConfig.copyWith(
          tag: executable.tag,
          executablePath: executable.executablePath,
        );
        snapshot = null;
        releaseExecutable = executable;
      } else {
        tracker.start(LocalDeploymentStep.downloadSource, detail: chosenTag);
        final ensured = await _sourceRepository.ensureSnapshot(
          tag: chosenTag,
          directories: directories,
          network: network,
          progress: tracker,
          cancellation: cancellation,
          rollingCommitSha: pinnedCommit,
        );
        cancellation?.throwIfCancelled();
        tracker.complete(
          LocalDeploymentStep.downloadSource,
          detail: ensured.tag,
        );
        config = instanceTemplate.copyWith(
          runtimeMode: LocalRuntimeMode.source,
          tag: ensured.tag,
          commitSha: ensured.tag == rollingVersionId ? ensured.commitSha : null,
          sourceDir: ensured.directory,
        );
        snapshot = ensured;
        releaseExecutable = null;
      }
      cancellation?.throwIfCancelled();
      final password = LocalBootstrap.generatePassword();
      await LocalWebUiAuth.ensureAuthFile(
        path: LocalInstancePaths(config).authPath,
        password: password,
      );
      cancellation?.throwIfCancelled();
      final rawName = name ?? info.manifest.instanceName;
      final zipStem = p.basenameWithoutExtension(archivePath).trim();
      final chosenName = rawName != null && rawName.trim().isNotEmpty
          ? rawName.trim()
          : (zipStem.isNotEmpty ? zipStem : 'OlivOS ${config.tag}');
      final profile = InstanceProfile(
        id: id,
        name: chosenName,
        baseUrl: 'http://127.0.0.1:$resolvedPort',
        autoLogin: true,
        kind: InstanceKind.local,
        local: config,
      );
      return LocalInstanceCreation(
        profile: profile,
        password: password,
        snapshot: snapshot,
        releaseExecutable: releaseExecutable,
      );
    } on LocalInstanceCancelledException {
      tracker.failActive(detail: '已取消');
      await _rollbackImport(
        stagingPath: stagingPath,
        createdInstanceDir: createdInstanceDir,
        createdTargetDirectory: createdTargetDirectory,
        promotedData: promotedData,
        paths: cleanupPaths,
      );
      rethrow;
    } on LocalInstanceArchiveException catch (error) {
      tracker.failActive(detail: error.message);
      await _rollbackImport(
        stagingPath: stagingPath,
        createdInstanceDir: createdInstanceDir,
        createdTargetDirectory: createdTargetDirectory,
        promotedData: promotedData,
        paths: cleanupPaths,
      );
      throw LocalInstanceException(error.message);
    } on LocalInstanceException catch (error) {
      tracker.failActive(detail: error.message);
      await _rollbackImport(
        stagingPath: stagingPath,
        createdInstanceDir: createdInstanceDir,
        createdTargetDirectory: createdTargetDirectory,
        promotedData: promotedData,
        paths: cleanupPaths,
      );
      rethrow;
    } catch (error) {
      tracker.failActive(detail: '$error');
      await _rollbackImport(
        stagingPath: stagingPath,
        createdInstanceDir: createdInstanceDir,
        createdTargetDirectory: createdTargetDirectory,
        promotedData: promotedData,
        paths: cleanupPaths,
      );
      throw LocalInstanceException('导入数据包失败：$error');
    }
  }

  Future<void> _rollbackImport({
    required String? stagingPath,
    required String? createdInstanceDir,
    required bool createdTargetDirectory,
    required bool promotedData,
    required LocalInstancePaths? paths,
  }) async {
    if (stagingPath != null) {
      await _deletePath(stagingPath);
    }
    if (createdInstanceDir == null) return;
    if (createdTargetDirectory) {
      await _deletePath(createdInstanceDir);
      return;
    }
    if (paths != null) {
      if (promotedData) {
        await _deletePath(paths.dataDirectory);
      }
      await _deletePath(paths.runtimeDirectory);
    }
  }

  Future<void> _deletePath(String path) async {
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return;
      if (type == FileSystemEntityType.directory) {
        await Directory(path).delete(recursive: true);
      } else {
        await File(path).delete();
      }
    } catch (_) {
      // Best-effort cleanup of obsolete runtime files.
    }
  }

  Future<void> resetInstanceCredentials(
    InstanceProfile profile,
    String newPassword, {
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    if (!profile.isLocal || profile.local == null) {
      throw const LocalInstanceException('只能重置本地实例的登录凭证');
    }
    if (newPassword.isEmpty) {
      throw const LocalInstanceException('密码不能为空');
    }
    try {
      await _runtime.resetWebUiPassword(
        profile: profile,
        password: newPassword,
      );
    } on LocalInstanceException {
      rethrow;
    } catch (error) {
      throw LocalInstanceException('重置本地实例登录凭证失败：$error');
    }
    cancellation?.throwIfCancelled();
  }

  Future<void> restoreRunningInstance() => _runtime.restoreRunningInstance();

  Future<void> stopInstance(String instanceId) async {
    final queued = _startQueue
        .where((request) => request.profile.id == instanceId)
        .toList();
    if (queued.isNotEmpty) {
      for (final request in queued) {
        _startQueue.remove(request);
        request.cancellation.cancel();
        if (!request.completer.isCompleted) {
          request.completer.completeError(
            const LocalInstanceCancelledException(),
          );
        }
      }
      final queuedFuture = _instanceOperationFutures[instanceId];
      if (queuedFuture != null) {
        try {
          await queuedFuture;
        } catch (_) {
          // Cancellation already reset the queued startup.
        }
      }
      await _runtime.stop(instanceId);
      return;
    }
    final operation = _instanceOperations[instanceId];
    final operationFuture = _instanceOperationFutures[instanceId];
    if (operation != null) {
      operation.cancel();
      if (operationFuture != null) {
        try {
          await operationFuture;
        } catch (_) {
          // Cancellation has already cleaned up the start flow.
        }
      }
    }
    await _runtime.stop(instanceId);
  }

  Future<void> stopAll() async {
    final queued = List<_QueuedLocalStart>.from(_startQueue);
    _startQueue.clear();
    for (final request in queued) {
      request.cancellation.cancel();
      if (!request.completer.isCompleted) {
        request.completer.completeError(
          const LocalInstanceCancelledException(),
        );
      }
    }
    final operations = _instanceOperations.values.toList();
    final futures = _instanceOperationFutures.values.toList();
    for (final operation in operations) {
      operation.cancel();
    }
    for (final future in futures) {
      try {
        await future;
      } catch (_) {
        // Continue stopping remaining instances.
      }
    }
    await _runtime.stopAll();
  }

  InstanceStore get _profilesStore =>
      _configuredInstanceStore ??
      (_lazyInstanceStore ??= InstanceStore(
        dataDirectory: _settingsStore.dataDirectory,
      ));

  Future<Set<int>> _reservedLocalPortsForNewInstance() async {
    if (_usesAndroidLocalRuntime) return const <int>{};
    try {
      final profiles = await _profilesStore.loadProfiles();
      return <int>{
        for (final profile in profiles)
          if (profile.isLocal && profile.local != null) profile.local!.port,
      };
    } catch (_) {
      return const <int>{};
    }
  }

  Future<int> _allocateLocalPort({int? requestedPort}) async {
    final reserved = await _reservedLocalPortsForNewInstance();
    if (requestedPort != null) {
      if (reserved.contains(requestedPort)) {
        throw LocalInstanceException('端口 $requestedPort 已被其他本地实例使用');
      }
      return requestedPort;
    }
    final customAllocator = portAllocator;
    if (customAllocator != null) return customAllocator();
    return findAvailableLocalPort(excludePorts: reserved);
  }

  LocalInstanceState stateOf(String instanceId) => _runtime.stateOf(instanceId);

  Stream<Map<String, LocalInstanceState>> get stateStream =>
      _runtime.stateStream;

  Future<void> dispose() async {
    await _lazyInstanceRuntime?.dispose();
  }
}

/// Default port allocator: tries ports starting at 20480 on loopback IPv4.
///
/// Ports in [excludePorts] are skipped even when the operating system would
/// allow binding them, so every local instance gets its own stable port while
/// another instance is stopped.
Future<int> findAvailableLocalPort({
  int startPort = 20480,
  int attempts = 100,
  Set<int> excludePorts = const <int>{},
  Future<bool> Function(int port)? isAvailable,
}) async {
  final checker = isAvailable ?? isLoopbackPortAvailable;
  for (var offset = 0; offset < attempts; offset++) {
    final port = startPort + offset;
    if (port > 65535) break;
    if (excludePorts.contains(port)) continue;
    if (await checker(port)) return port;
  }
  throw LocalInstanceException('无法在 $startPort 起找到可用的本地端口');
}

Future<bool> isLoopbackPortAvailable(int port) async {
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

class _QueuedLocalStart {
  _QueuedLocalStart({
    required this.profile,
    required this.password,
    required this.language,
    required this.onProgress,
    required this.cancellation,
  });

  final InstanceProfile profile;
  final String password;
  final String? language;
  final LocalDeploymentProgressCallback? onProgress;
  final LocalOperationCancellation cancellation;
  final Completer<InstanceProfile> completer = Completer<InstanceProfile>();
}
