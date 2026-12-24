import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_data_archive.dart';
import '../data/local_instance_runtime.dart';
import '../data/local_instance_service.dart';
import '../data/local_operation_cancellation.dart';
import '../data/source_repository.dart';
import '../core/platform_capabilities.dart';
import '../core/url_utils.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import 'instances_provider.dart';
import 'theme_mode_provider.dart';

final localInstanceServiceProvider = Provider<LocalInstanceService>((ref) {
  return LocalInstanceService(settingsStore: ref.watch(settingsStoreProvider));
});

/// Checks whether a loopback port can be bound; overridable in widget tests.
final localPortAvailabilityCheckerProvider =
    Provider<Future<bool> Function(int port)>((ref) => isLoopbackPortAvailable);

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
        !usesAndroidLocalRuntime &&
        !service.stateOf(profile.id).isRunning) {
      effectiveProfile = await _resolveLocalPortConflict(profile);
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

  /// Ensures every local instance uses a distinct loopback port.
  ///
  /// Older versions allocated ports without considering other local instance
  /// profiles, so multiple instances could share `127.0.0.1:20480`; starting
  /// one would then open another instance's WebUI. The instance being started
  /// keeps its port when nothing is running there, while stopped instances
  /// sharing that port are moved to free ports. If another instance is already
  /// running on the port (or an unrelated process owns it), the started
  /// instance moves instead. Updated profiles are saved so the WebUI URL and
  /// the configured port stay in sync.
  Future<InstanceProfile> _resolveLocalPortConflict(
    InstanceProfile profile,
  ) async {
    final config = profile.local!;
    final service = ref.read(localInstanceServiceProvider);
    final store = ref.read(instanceStoreProvider);
    List<InstanceProfile> profiles;
    try {
      profiles = await store.loadProfiles();
    } catch (_) {
      profiles =
          ref.read(instancesProvider).value ?? <InstanceProfile>[profile];
    }
    final otherLocal = profiles
        .where(
          (other) =>
              other.id != profile.id && other.isLocal && other.local != null,
        )
        .toList();
    final samePort = otherLocal
        .where((other) => other.local!.port == config.port)
        .toList();
    final occupiedByRunningInstance = samePort.any((other) {
      final state = service.stateOf(other.id);
      return state.isRunning || state.isTransitioning;
    });
    final portAvailable =
        !occupiedByRunningInstance &&
        await ref.read(localPortAvailabilityCheckerProvider)(config.port);
    var updatedCurrent = profile;
    final updates = <String, InstanceProfile>{};
    if (!portAvailable) {
      final newPort = await findAvailableLocalPort(
        excludePorts: {
          for (final other in otherLocal) other.local!.port,
          config.port,
        },
      );
      updatedCurrent = profile.copyWith(
        baseUrl: replaceBaseUrlPort(profile.baseUrl, newPort),
        local: config.copyWith(port: newPort),
      );
      updates[profile.id] = updatedCurrent;
    } else if (samePort.isNotEmpty) {
      final usedPorts = <int>{
        for (final other in otherLocal) other.local!.port,
        config.port,
      };
      for (final other in samePort) {
        final state = service.stateOf(other.id);
        if (state.isRunning || state.isTransitioning) continue;
        final newPort = await findAvailableLocalPort(excludePorts: usedPorts);
        usedPorts.add(newPort);
        updates[other.id] = other.copyWith(
          baseUrl: replaceBaseUrlPort(other.baseUrl, newPort),
          local: other.local!.copyWith(port: newPort),
        );
      }
    }
    if (updates.isEmpty) return updatedCurrent;
    final notifier = ref.read(instancesProvider.notifier);
    for (final updated in updates.values) {
      await notifier.addPreparedProfile(profile: updated);
    }
    return updatedCurrent;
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
