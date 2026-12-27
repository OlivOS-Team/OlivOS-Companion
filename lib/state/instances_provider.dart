import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/local_instance_paths.dart';
import '../core/url_utils.dart';
import '../data/config_transfer.dart';
import '../data/instance_store.dart';
import '../data/instance_version_service.dart';
import '../data/local_instance_runtime.dart';
import '../models/instance_profile.dart';
import 'local_webui_config_provider.dart';

final instanceStoreProvider = Provider<InstanceStore>((ref) => InstanceStore());

/// Fetches OlivOS version metadata for remote instances over `/api/health`
/// and for local instances without network access.
final instanceVersionFetcherProvider = Provider<InstanceVersionFetcher>(
  (ref) => InstanceVersionFetcher(),
);

final instancesProvider =
    AsyncNotifierProvider<InstancesNotifier, List<InstanceProfile>>(
      InstancesNotifier.new,
    );

String _profilesSignature(List<InstanceProfile> profiles) =>
    jsonEncode(profiles.map((profile) => profile.toJson()).toList());

class InstancesNotifier extends AsyncNotifier<List<InstanceProfile>> {
  static const _maxConcurrentVersionRefreshes = 4;

  final Set<String> _versionRefreshInFlight = <String>{};
  Future<void> _versionWriteQueue = Future<void>.value();

  @override
  Future<List<InstanceProfile>> build() async {
    final store = ref.read(instanceStoreProvider);
    final initial = await store.loadProfiles();
    if (ref.mounted) {
      final subscription = store.watchProfiles().listen((profiles) {
        final current = state.value;
        if (current != null &&
            _profilesSignature(current) == _profilesSignature(profiles)) {
          return;
        }
        state = AsyncData(profiles);
      });
      ref.onDispose(subscription.cancel);
    }
    return initial;
  }

  Future<void> addProfile({
    required String name,
    required String baseUrl,
    required bool autoLogin,
    String? password,
  }) async {
    final store = ref.read(instanceStoreProvider);
    final profile = InstanceProfile(
      id: const Uuid().v4(),
      name: name,
      baseUrl: baseUrl,
      autoLogin: autoLogin,
    );
    final current = await store.loadProfiles();
    final updated = [...current, profile];
    await store.saveProfiles(updated);
    if (autoLogin && password != null && password.isNotEmpty) {
      await store.savePassword(profile.id, password);
    }
    state = AsyncData(updated);
    scheduleVersionRefresh(<InstanceProfile>[profile]);
  }

  Future<void> updateProfile({
    required String id,
    required String name,
    required String baseUrl,
    required bool autoLogin,
    String? password,
  }) async {
    final store = ref.read(instanceStoreProvider);
    final current = await store.loadProfiles();
    final index = current.indexWhere((profile) => profile.id == id);
    if (index < 0) return;

    final existing = current[index];
    final baseUrlChanged = existing.baseUrl != baseUrl;
    final updated = [...current];
    updated[index] = InstanceProfile(
      id: existing.id,
      name: name,
      baseUrl: baseUrl,
      autoLogin: autoLogin,
      // Cached version data belongs to the previous server.
      version: baseUrlChanged ? null : existing.version,
      versionSlogan: baseUrlChanged ? null : existing.versionSlogan,
      kind: existing.kind,
      local: existing.local,
    );

    await store.saveProfiles(updated);
    if (!autoLogin) {
      await store.deletePassword(id);
    } else if (password != null && password.isNotEmpty) {
      await store.savePassword(id, password);
    }
    state = AsyncData(updated);
    scheduleVersionRefresh(<InstanceProfile>[updated[index]]);
  }

  Future<void> renameProfile(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final store = ref.read(instanceStoreProvider);
    final current = await store.loadProfiles();
    final index = current.indexWhere((profile) => profile.id == id);
    if (index < 0 || current[index].name == trimmed) return;
    final updated = [...current];
    updated[index] = current[index].copyWith(name: trimmed);
    await store.saveProfiles(updated);
    state = AsyncData(updated);
  }

  /// Updates the loopback port and WebUI URL of an existing local instance.
  Future<InstanceProfile> updateLocalPort({
    required String id,
    required int port,
  }) async {
    if (port < 1 || port > 65535) {
      throw const LocalInstanceException('端口必须是 1–65535 的整数');
    }
    final store = ref.read(instanceStoreProvider);
    final current = await store.loadProfiles();
    final index = current.indexWhere((profile) => profile.id == id);
    if (index < 0) {
      throw const LocalInstanceException('找不到该实例');
    }
    final existing = current[index];
    final config = existing.local;
    if (!existing.isLocal || config == null) {
      throw const LocalInstanceException('该实例不是本地实例');
    }
    final configStore = ref.read(localWebUiConfigStoreProvider);
    for (final other in current) {
      final otherConfig = other.local;
      if (other.id == id || !other.isLocal || otherConfig == null) continue;
      var otherPort = otherConfig.port;
      try {
        otherPort = (await configStore.read(LocalInstancePaths(otherConfig)))
            .port;
      } catch (_) {
        // Fall back to the cached port when the other config is unreadable.
      }
      if (otherPort == port) {
        throw LocalInstanceException('端口 $port 已被其他本地实例使用');
      }
    }
    await configStore.writePort(LocalInstancePaths(config), port);
    final updated = existing.copyWith(
      baseUrl: replaceBaseUrlPort(existing.baseUrl, port),
      local: config.copyWith(port: port),
    );
    final next = [...current];
    next[index] = updated;
    await store.saveProfiles(next);
    state = AsyncData(next);
    return updated;
  }

  /// Toggles whether a local instance starts automatically after app launch.
  Future<void> setLocalAutoStart({
    required String id,
    required bool autoStart,
  }) async {
    final store = ref.read(instanceStoreProvider);
    final current = await store.loadProfiles();
    final index = current.indexWhere((profile) => profile.id == id);
    if (index < 0) {
      throw const LocalInstanceException('找不到该实例');
    }
    final existing = current[index];
    final config = existing.local;
    if (!existing.isLocal || config == null) {
      throw const LocalInstanceException('该实例不是本地实例');
    }
    if (config.autoStart == autoStart) return;
    final updated = existing.copyWith(
      local: config.copyWith(autoStart: autoStart),
    );
    final next = [...current];
    next[index] = updated;
    await store.saveProfiles(next);
    state = AsyncData(next);
  }

  Future<void> addPreparedProfile({
    required InstanceProfile profile,
    String? password,
  }) async {
    final store = ref.read(instanceStoreProvider);
    final current = await store.loadProfiles();
    final updated = [...current];
    final index = updated.indexWhere((item) => item.id == profile.id);
    if (index >= 0) {
      updated[index] = profile;
    } else {
      updated.add(profile);
    }
    await store.saveProfiles(updated);
    if (profile.autoLogin && password != null && password.isNotEmpty) {
      await store.savePassword(profile.id, password);
    }
    state = AsyncData(updated);
    scheduleVersionRefresh(<InstanceProfile>[profile]);
  }

  Future<int> importConfig(List<InstanceConfigEntry> entries) async {
    final store = ref.read(instanceStoreProvider);
    final current = await store.loadProfiles();
    final updated = [...current];

    for (final entry in entries) {
      final index = updated.indexWhere(
        (profile) => !profile.isLocal && profile.baseUrl == entry.baseUrl,
      );
      if (index >= 0) {
        final existing = updated[index];
        updated[index] = existing.copyWith(
          name: entry.name,
          autoLogin: entry.autoLogin,
        );
        if (!entry.autoLogin) {
          await store.deletePassword(existing.id);
        } else if (entry.password != null) {
          await store.savePassword(existing.id, entry.password!);
        }
        continue;
      }

      final profile = InstanceProfile(
        id: const Uuid().v4(),
        name: entry.name,
        baseUrl: entry.baseUrl,
        autoLogin: entry.autoLogin,
      );
      updated.add(profile);
      if (entry.autoLogin && entry.password != null) {
        await store.savePassword(profile.id, entry.password!);
      }
    }

    await store.saveProfiles(updated);
    state = AsyncData(updated);
    scheduleVersionRefresh(updated.where((profile) => !profile.isLocal));
    return entries.length;
  }

  String _versionIdentity(InstanceProfile profile) {
    final local = profile.local;
    return <String>[
      profile.id,
      profile.isLocal ? 'local' : 'remote',
      profile.baseUrl,
      local?.sourceDir ?? '',
      local?.tag ?? '',
      local?.runtimeMode.name ?? '',
      local?.executablePath ?? '',
    ].join('|');
  }

  /// Refreshes cached version metadata for every known profile without
  /// blocking the caller. Used after tray/app startup.
  void scheduleAllVersionRefresh() {
    unawaited(() async {
      try {
        final profiles =
            state.value ?? await ref.read(instanceStoreProvider).loadProfiles();
        if (!ref.mounted) return;
        await _refreshVersions(profiles);
      } catch (_) {
        // Version refresh is best-effort and must never interrupt startup.
      }
    }());
  }

  /// Schedules background version refreshes for [profiles]. Callers do not
  /// await network I/O, and unreachable instances keep their cached version.
  void scheduleVersionRefresh(Iterable<InstanceProfile> profiles) {
    final targets = profiles.toList(growable: false);
    if (targets.isEmpty) return;
    unawaited(_refreshVersions(targets));
  }

  /// Refreshes cached version metadata for a single profile and awaits it.
  Future<void> refreshVersion(InstanceProfile profile) =>
      _refreshVersions(<InstanceProfile>[profile]);

  Future<void> _refreshVersions(List<InstanceProfile> profiles) async {
    if (profiles.isEmpty) return;
    final fetcher = ref.read(instanceVersionFetcherProvider);
    final pending = <InstanceProfile>[];
    for (final profile in profiles) {
      final key = _versionIdentity(profile);
      if (_versionRefreshInFlight.add(key)) {
        pending.add(profile);
      }
    }
    if (pending.isEmpty) return;
    var next = 0;
    Future<void> worker() async {
      while (true) {
        if (next >= pending.length) return;
        final profile = pending[next++];
        final key = _versionIdentity(profile);
        try {
          await _refreshOneVersion(fetcher, profile);
        } catch (_) {
          // Offline or malformed instances keep their cached version.
        } finally {
          _versionRefreshInFlight.remove(key);
        }
      }
    }

    final workerCount = pending.length < _maxConcurrentVersionRefreshes
        ? pending.length
        : _maxConcurrentVersionRefreshes;
    await Future.wait(<Future<void>>[
      for (var i = 0; i < workerCount; i++) worker(),
    ]);
  }

  Future<void> _refreshOneVersion(
    InstanceVersionFetcher fetcher,
    InstanceProfile profile,
  ) async {
    final store = ref.read(instanceStoreProvider);
    final before = await store.loadProfiles();
    final initialIndex = before.indexWhere((item) => item.id == profile.id);
    if (initialIndex < 0) return;
    final initial = before[initialIndex];
    final initialIdentity = _versionIdentity(initial);
    if (initialIdentity != _versionIdentity(profile)) return;
    final version = await fetcher.fetch(initial);
    if (version == null) return;
    final writeDone = Completer<void>();
    final previousWrite = _versionWriteQueue;
    _versionWriteQueue = writeDone.future;
    try {
      await previousWrite.catchError((_) {});
      final latest = await store.loadProfiles();
      final index = latest.indexWhere((item) => item.id == initial.id);
      if (index < 0) return;
      final target = latest[index];
      if (_versionIdentity(target) != initialIdentity) return;
      if (target.version == version.version &&
          target.versionSlogan == version.slogan) {
        return;
      }
      final updated = <InstanceProfile>[...latest];
      updated[index] = target.copyWith(
        version: version.version,
        versionSlogan: version.slogan,
      );
      await store.saveProfiles(updated);
      if (ref.mounted && state.hasValue) {
        state = AsyncData(updated);
      }
    } finally {
      writeDone.complete();
    }
  }

  List<InstanceProfile> _applyOrder(
    List<InstanceProfile> profiles,
    List<String> orderedIds,
  ) {
    final byId = <String, InstanceProfile>{
      for (final profile in profiles) profile.id: profile,
    };
    final seen = <String>{};
    final reordered = <InstanceProfile>[];
    for (final id in orderedIds) {
      final profile = byId[id];
      if (profile != null && seen.add(id)) {
        reordered.add(profile);
      }
    }
    for (final profile in profiles) {
      if (seen.add(profile.id)) {
        reordered.add(profile);
      }
    }
    return reordered;
  }

  bool _sameOrder(List<InstanceProfile> a, List<InstanceProfile> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  /// Reorders instances by [orderedIds], merging any profiles added by other
  /// windows into the end of the list.
  Future<void> reorderProfiles(List<String> orderedIds) async {
    final store = ref.read(instanceStoreProvider);
    final cached = state.value;
    if (cached != null) {
      final optimistic = _applyOrder(cached, orderedIds);
      if (!_sameOrder(cached, optimistic)) {
        state = AsyncData(optimistic);
      }
    }
    try {
      final current = await store.loadProfiles();
      final reordered = _applyOrder(current, orderedIds);
      if (!_sameOrder(current, reordered)) {
        await store.saveProfiles(reordered);
      }
      if (ref.mounted) {
        state = AsyncData(reordered);
      }
    } catch (error) {
      try {
        final latest = await store.loadProfiles();
        if (ref.mounted) state = AsyncData(latest);
      } catch (_) {
        // Keep the error for the caller when the store cannot be reloaded.
      }
      rethrow;
    }
  }

  Future<void> removeProfile(String id) {
    return removeProfiles([id]);
  }

  Future<void> removeProfiles(Iterable<String> ids) async {
    final removedIds = ids.toSet();
    if (removedIds.isEmpty) return;

    final store = ref.read(instanceStoreProvider);
    final current = await store.loadProfiles();
    final removed = current
        .where((profile) => removedIds.contains(profile.id))
        .map((profile) => profile.id)
        .toList();
    if (removed.isEmpty) return;

    final updated = current
        .where((profile) => !removedIds.contains(profile.id))
        .toList();
    await store.saveProfiles(updated);
    for (final id in removed) {
      await store.deletePassword(id);
    }
    state = AsyncData(updated);
  }
}
