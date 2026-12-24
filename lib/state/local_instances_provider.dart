import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_data_archive.dart';
import '../data/local_instance_runtime.dart';
import '../data/local_instance_service.dart';
import '../data/local_operation_cancellation.dart';
import '../data/local_webui_config.dart';
import '../data/source_repository.dart';
import '../core/local_instance_paths.dart';
import '../core/platform_capabilities.dart';
import '../core/url_utils.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import 'instances_provider.dart';
import 'local_webui_config_provider.dart';
import 'theme_mode_provider.dart';

final localInstanceServiceProvider = Provider<LocalInstanceService>((ref) {
  return LocalInstanceService(settingsStore: ref.watch(settingsStoreProvider));
});

final sourceRepositoryProvider = Provider<SourceRepository>((ref) {
  return SourceRepository();
});

final localInstanceStatesProvider =
    NotifierProvider<
      LocalInstanceStatesNotifier,
      Map<String, LocalInstanceState>
    >(LocalInstanceStatesNotifier.new);

class LocalInstanceStatesNotifier
    extends Notifier<Map<String, LocalInstanceState>> {
  StreamSubscription<Map<String, LocalInstanceState>>? _subscription;
  Future<void>? _restoreFuture;

  @override
  Map<String, LocalInstanceState> build() {
    final service = ref.read(localInstanceServiceProvider);
    _subscription?.cancel();
    _subscription = service.stateStream.listen((states) {
      state = Map<String, LocalInstanceState>.unmodifiable(states);
    });
    _restoreFuture = _restoreRunningInstance(service);
    ref.onDispose(() => _subscription?.cancel());
    return const <String, LocalInstanceState>{};
  }

  Future<void> _restoreRunningInstance(LocalInstanceService service) async {
    if (!usesAndroidLocalRuntime) return;
    try {
      await service.restoreRunningInstance();
    } catch (_) {
      // Recovery is best-effort.
    }
  }

  /// Waits for the initial Android running-state restoration to finish.
  Future<void> ensureRestored() => _restoreFuture ?? Future<void>.value();

  LocalInstanceState stateOf(String instanceId) =>
      state[instanceId] ?? LocalInstanceState.stopped;

  /// Creates, downloads and saves a new local instance profile.
  Future<LocalInstanceCreation> createAndSave({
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
    final service = ref.read(localInstanceServiceProvider);
    final creation = await service.createInstance(
      instanceId: instanceId,
      name: name,
      tag: tag,
      pythonSelection: pythonSelection,
      runtimeMode: runtimeMode,
      port: port,
      instanceDir: instanceDir,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    await ref
        .read(instancesProvider.notifier)
        .addPreparedProfile(
          profile: creation.profile,
          password: creation.password,
        );
    return creation;
  }

  Future<InstanceProfile> start({
    required InstanceProfile profile,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final service = ref.read(localInstanceServiceProvider);
    var effectiveProfile = profile;
    if (profile.isLocal &&
        profile.local != null &&
        !service.stateOf(profile.id).isRunning) {
      effectiveProfile = await _prepareLocalWebUiProfile(profile);
    }
    final store = ref.read(instanceStoreProvider);
    final password = await store.readPassword(profile.id) ?? '';
    if (password.isEmpty) {
      throw const LocalInstanceException('缺少本地实例的 WebUI 密码');
    }
    await service.startInstance(
      profile: effectiveProfile,
      password: password,
      language: language,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    return effectiveProfile;
  }

  /// Aligns the profile with the instance's OlivOS `config.json` WebUI
  /// endpoint and fixes the port before starting when it is unavailable.
  ///
  /// The WebUI host and port continue to come from OlivOS configuration. When
  /// another process already owns that port (another local instance or an
  /// unrelated program), a free port is picked, written back to `config.json`
  /// and synced into `instances.json` so the WebUI URL follows.
  Future<InstanceProfile> _prepareLocalWebUiProfile(
    InstanceProfile profile,
  ) async {
    final config = profile.local!;
    final configStore = ref.read(localWebUiConfigStoreProvider);
    final paths = LocalInstancePaths(config);
    final webUi = await configStore.read(paths);
    final profiles = await _loadProfilesForPortSync();
    final reservedPorts = <int>{};
    for (final other in profiles) {
      final otherConfig = other.local;
      if (other.id == profile.id || !other.isLocal || otherConfig == null) {
        continue;
      }
      var otherPort = otherConfig.port;
      try {
        final otherWebUi = await configStore.read(
          LocalInstancePaths(otherConfig),
        );
        otherPort = otherWebUi.port;
      } catch (_) {
        // Fall back to the cached port when the other config is unreadable.
      }
      reservedPorts.add(otherPort);
    }
    var available = false;
    try {
      available = await configStore.isPortAvailable(webUi.host, webUi.port);
    } catch (_) {
      available = false;
    }
    var effectivePort = webUi.port;
    if (!available) {
      effectivePort = await findAvailablePortForHost(
        host: webUi.host,
        excludePorts: {...reservedPorts, webUi.port},
      );
      await configStore.writePort(paths, effectivePort);
    }
    final uri = Uri.tryParse(profile.baseUrl);
    final baseUrlPort = uri != null && uri.hasPort ? uri.port : null;
    if (config.port == effectivePort && baseUrlPort == effectivePort) {
      return profile;
    }
    final updated = profile.copyWith(
      baseUrl: replaceBaseUrlPort(profile.baseUrl, effectivePort),
      local: config.copyWith(port: effectivePort),
    );
    await ref
        .read(instancesProvider.notifier)
        .addPreparedProfile(profile: updated);
    return updated;
  }

  Future<List<InstanceProfile>> _loadProfilesForPortSync() async {
    try {
      return await ref.read(instanceStoreProvider).loadProfiles();
    } catch (_) {
      return ref.read(instancesProvider).value ?? const <InstanceProfile>[];
    }
  }

  Future<void> resetCredentials({
    required InstanceProfile profile,
    required String password,
    LocalOperationCancellation? cancellation,
  }) async {
    await ref
        .read(localInstanceServiceProvider)
        .resetInstanceCredentials(
          profile,
          password,
          cancellation: cancellation,
        );
    await ref.read(instanceStoreProvider).savePassword(profile.id, password);
  }

  Future<void> stop(String instanceId) =>
      ref.read(localInstanceServiceProvider).stopInstance(instanceId);

  Future<LocalInstanceUpdateResult> updateSource({
    required InstanceProfile profile,
    required String tag,
    String? pythonSelection,
    LocalRuntimeMode? runtimeMode,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    final service = ref.read(localInstanceServiceProvider);
    final result = await service.updateInstanceSource(
      profile: profile,
      tag: tag,
      pythonSelection: pythonSelection,
      runtimeMode: runtimeMode,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    await ref
        .read(instancesProvider.notifier)
        .addPreparedProfile(profile: result.profile);
    if (profile.local?.isRollingVersion == true ||
        result.profile.local?.isRollingVersion == true) {
      _scheduleRollingCleanup(
        service,
        keepDirectory: result.profile.local?.sourceDir,
      );
    }
    return result;
  }

  void _scheduleRollingCleanup(
    LocalInstanceService service, {
    String? keepDirectory,
  }) {
    final profiles =
        ref.read(instancesProvider).value ?? const <InstanceProfile>[];
    unawaited(() async {
      try {
        await service.cleanupRollingSnapshots(
          profiles: profiles,
          keepDirectory: keepDirectory,
        );
      } catch (_) {
        // Cleanup is best-effort and must not fail the operation.
      }
    }());
  }

  Future<void> stopAll() => ref.read(localInstanceServiceProvider).stopAll();

  Future<LocalInstanceArchiveInfo> inspectArchive(String archivePath) {
    return ref
        .read(localInstanceServiceProvider)
        .inspectInstanceDataArchive(archivePath);
  }

  Future<String> exportData({
    required InstanceProfile profile,
    required String destinationPath,
    String? appVersion,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) {
    return ref
        .read(localInstanceServiceProvider)
        .exportInstanceData(
          profile: profile,
          destinationPath: destinationPath,
          appVersion: appVersion,
          onProgress: onProgress,
          cancellation: cancellation,
        );
  }

  Future<void> rebuildEnvironment({
    required InstanceProfile profile,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) {
    return ref
        .read(localInstanceServiceProvider)
        .rebuildEnvironment(
          profile,
          onProgress: onProgress,
          cancellation: cancellation,
        );
  }

  Future<LocalInstanceCreation> importDataAndSave({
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
    final service = ref.read(localInstanceServiceProvider);
    final creation = await service.importInstanceData(
      archivePath: archivePath,
      instanceId: instanceId,
      name: name,
      tag: tag,
      pythonSelection: pythonSelection,
      runtimeMode: runtimeMode,
      port: port,
      instanceDir: instanceDir,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    await ref
        .read(instancesProvider.notifier)
        .addPreparedProfile(
          profile: creation.profile,
          password: creation.password,
        );
    if (creation.profile.local?.isRollingVersion == true) {
      _scheduleRollingCleanup(
        service,
        keepDirectory: creation.profile.local?.sourceDir,
      );
    }
    return creation;
  }
}
