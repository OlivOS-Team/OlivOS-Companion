import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_data_archive.dart';
import '../data/local_instance_runtime.dart';
import '../data/local_instance_service.dart';
import '../data/local_operation_cancellation.dart';
import '../data/source_repository.dart';
import '../core/platform_capabilities.dart';
import '../core/webui_language.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import 'instances_provider.dart';
import 'language_mode_provider.dart';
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
    unawaited(_autoStartAfterRestore(service));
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

  Future<void> _autoStartAfterRestore(LocalInstanceService service) async {
    try {
      await _restoreFuture;
    } catch (_) {
      // Continue with auto start even if restoration failed.
    }
    await _autoStartInstances(service);
  }

  Future<void> _autoStartInstances(LocalInstanceService service) async {
    try {
      final store = ref.read(instanceStoreProvider);
      List<InstanceProfile> profiles;
      try {
        profiles = await store.loadProfiles();
      } catch (_) {
        return;
      }
      var candidates = profiles
          .where(
            (profile) => profile.isLocal && profile.local?.autoStart == true,
          )
          .toList();
      if (candidates.isEmpty) return;
      if (usesAndroidLocalRuntime && candidates.length > 1) {
        // The Android full build runs only one local instance at a time.
        candidates = [candidates.first];
      }
      bool claimed;
      try {
        claimed = await service.claimAutoStart();
      } catch (_) {
        return;
      }
      if (!claimed) return;
      final language = webUiLanguageForSetting(
        ref.read(appLanguageProvider),
        systemLocaleName: Platform.localeName,
      );
      for (final profile in candidates) {
        if (!ref.mounted) return;
        try {
          final state = service.stateOf(profile.id);
          if (state.isRunning || state.isTransitioning) continue;
          final password = await store.readPassword(profile.id) ?? '';
          if (password.isEmpty) continue;
          // Send without awaiting so the service queue receives requests in
          // the page order and keeps later instances in the waiting state.
          unawaited(
            service
                .startInstance(
                  profile: profile,
                  password: password,
                  language: language,
                )
                .then<void>((_) {}, onError: (Object _) {}),
          );
        } catch (_) {
          // Keep starting the remaining auto-start instances.
        }
      }
    } catch (_) {
      // Auto start is best-effort and must not break the UI.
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
    final store = ref.read(instanceStoreProvider);
    final password = await store.readPassword(profile.id) ?? '';
    if (password.isEmpty) {
      throw const LocalInstanceException('缺少本地实例的 WebUI 密码');
    }
    final startedProfile = await service.startInstance(
      profile: profile,
      password: password,
      language: language,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    if (startedProfile.isLocal && startedProfile.local != null) {
      await ref
          .read(instancesProvider.notifier)
          .addPreparedProfile(profile: startedProfile);
    }
    return startedProfile;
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
