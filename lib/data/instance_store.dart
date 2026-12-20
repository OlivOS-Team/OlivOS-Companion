import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_paths.dart';
import '../models/instance_profile.dart';

class InstanceStore {
  InstanceStore({
    FlutterSecureStorage? secureStorage,
    this.dataDirectory,
    this.profileWatchInterval = const Duration(seconds: 1),
  }) : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const _profilesKey = 'instances.v1';
  static const _profilesFileName = 'instances.json';
  static const _passwordPrefix = 'password.';

  final FlutterSecureStorage _secureStorage;
  final Directory? dataDirectory;

  /// How often [watchProfiles] polls `instances.json` for external changes.
  final Duration profileWatchInterval;

  Future<File> _profilesFile() async {
    final directory = dataDirectory ?? await AppPaths.dataDirectory();
    return File(p.join(directory.path, _profilesFileName));
  }

  Future<List<InstanceProfile>> loadProfiles() async {
    final file = await _profilesFile();
    if (await file.exists()) {
      try {
        return _decode(await file.readAsString());
      } catch (_) {
        // Fall through to the legacy store so a damaged file does not hide
        // profiles from an older installation.
      }
    }

    if (AppPaths.isPortable) return [];
    return _migrateLegacyProfiles(file);
  }

  Future<void> saveProfiles(List<InstanceProfile> profiles) async {
    final file = await _profilesFile();
    await _writeProfiles(file, profiles);
  }

  /// Emits the latest profiles whenever `instances.json` changes on disk.
  ///
  /// The stream starts with the current file contents, so callers can keep
  /// multiple windows in sync. Polling avoids platform-specific file watcher
  /// differences and tolerates concurrent writes from other processes.
  Stream<List<InstanceProfile>> watchProfiles() {
    if (profileWatchInterval <= Duration.zero) {
      return const Stream<List<InstanceProfile>>.empty();
    }
    late final StreamController<List<InstanceProfile>> controller;
    Timer? timer;
    Future<File>? fileFuture;
    String? lastRaw;
    var checking = false;

    Future<void> check() async {
      if (checking || controller.isClosed) return;
      checking = true;
      try {
        final file = await (fileFuture ??= _profilesFile());
        String? raw;
        try {
          raw = await file.exists() ? await file.readAsString() : null;
        } catch (_) {
          return;
        }
        if (raw == lastRaw) return;
        final List<InstanceProfile> profiles;
        try {
          profiles = raw == null ? const <InstanceProfile>[] : _decode(raw);
        } catch (_) {
          // Retry on the next tick; another window may be mid-write.
          return;
        }
        lastRaw = raw;
        if (!controller.isClosed) controller.add(profiles);
      } finally {
        checking = false;
      }
    }

    controller = StreamController<List<InstanceProfile>>(
      onListen: () {
        unawaited(check());
        timer = Timer.periodic(profileWatchInterval, (_) => unawaited(check()));
      },
      onCancel: () {
        timer?.cancel();
        timer = null;
      },
    );
    return controller.stream;
  }

  Future<List<InstanceProfile>> _migrateLegacyProfiles(File file) async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString(_profilesKey);
    if (raw == null || raw.isEmpty) return [];

    try {
      final profiles = _decode(raw);
      if (profiles.isNotEmpty) {
        await _writeProfiles(file, profiles);
      }
      return profiles;
    } catch (_) {
      return [];
    }
  }

  List<InstanceProfile> _decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    return decoded
        .whereType<Map>()
        .map(
          (item) => InstanceProfile.fromJson(Map<String, dynamic>.from(item)),
        )
        .toList();
  }

  Future<void> _writeProfiles(File file, List<InstanceProfile> profiles) async {
    await file.parent.create(recursive: true);
    final payload = jsonEncode(
      profiles.map((profile) => profile.toJson()).toList(),
    );
    final temp = File(
      '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-$pid',
    );
    await temp.writeAsString(payload, flush: true);
    try {
      await temp.rename(file.path);
    } catch (_) {
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {
          // Fall through to the rename/write attempt below.
        }
      }
      try {
        await temp.rename(file.path);
      } catch (_) {
        await file.writeAsString(payload, flush: true);
        try {
          await temp.delete();
        } catch (_) {
          // Best-effort cleanup of the temporary file.
        }
      }
    }
  }

  Future<void> saveVersion({
    required String id,
    required String version,
    String? versionSlogan,
  }) async {
    final profiles = await loadProfiles();
    var changed = false;
    final updated = profiles.map((profile) {
      if (profile.id != id ||
          (profile.version == version &&
              profile.versionSlogan == versionSlogan)) {
        return profile;
      }
      changed = true;
      return profile.copyWith(version: version, versionSlogan: versionSlogan);
    }).toList();
    if (changed) await saveProfiles(updated);
  }

  Future<void> savePassword(String id, String password) async {
    if (password.isEmpty) return;
    await _secureStorage.write(key: '$_passwordPrefix$id', value: password);
  }

  Future<String?> readPassword(String id) {
    return _secureStorage.read(key: '$_passwordPrefix$id');
  }

  Future<void> deletePassword(String id) async {
    await _secureStorage.delete(key: '$_passwordPrefix$id');
  }
}
