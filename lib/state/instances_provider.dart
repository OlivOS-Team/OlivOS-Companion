import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/local_instance_paths.dart';
import '../core/url_utils.dart';
import '../data/config_transfer.dart';
import '../data/instance_store.dart';
import '../data/local_instance_runtime.dart';
import '../models/instance_profile.dart';
import 'local_webui_config_provider.dart';

final instanceStoreProvider = Provider<InstanceStore>((ref) => InstanceStore());

final instancesProvider =
    AsyncNotifierProvider<InstancesNotifier, List<InstanceProfile>>(
      InstancesNotifier.new,
    );

String _profilesSignature(List<InstanceProfile> profiles) =>
    jsonEncode(profiles.map((profile) => profile.toJson()).toList());

class InstancesNotifier extends AsyncNotifier<List<InstanceProfile>> {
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
    return entries.length;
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
