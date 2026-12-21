import 'dart:convert';
import 'dart:io';

import '../core/local_instance_paths.dart';
import 'local_operation_cancellation.dart';
import 'local_webui_auth.dart';

/// Prepares minimal patch configuration and WebUI credentials for release
/// builds.
///
/// Release CLI executables use OlivOS's built-in default configuration; the
/// WebUI host/port and language are supplied through environment variables.
class LocalReleaseBootstrap {
  const LocalReleaseBootstrap();

  Future<void> prepare({
    required LocalInstancePaths paths,
    required int port,
    required String password,
    String? language,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    if (port <= 0 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'Port out of range');
    }
    await Directory(paths.confDirectory).create(recursive: true);
    await Directory(paths.logsDirectory).create(recursive: true);
    cancellation?.throwIfCancelled();
    final configFile = File(paths.patchConfPath);
    Map<String, dynamic> config = <String, dynamic>{
      'system': <String, dynamic>{'name': 'OlivOS'},
    };
    if (await configFile.exists()) {
      try {
        final decoded = jsonDecode(await configFile.readAsString());
        if (decoded is Map) {
          config = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        // Replace unreadable patch configuration with a minimal valid one.
      }
    }
    if (config['system'] is! Map) {
      config['system'] = <String, dynamic>{'name': 'OlivOS'};
    } else {
      config['system'] = Map<String, dynamic>.from(config['system'] as Map);
    }
    final system = config['system'] as Map<String, dynamic>;
    if (system['name'] is! String ||
        (system['name'] as String).trim().isEmpty) {
      system['name'] = 'OlivOS';
    }
    if (language != null && language.trim().isNotEmpty) {
      system['language'] = language.trim();
    }
    final models = config['models'] is Map
        ? Map<String, dynamic>.from(config['models'] as Map)
        : <String, dynamic>{};
    final update = models['OlivOS_update_check'] is Map
        ? Map<String, dynamic>.from(models['OlivOS_update_check'] as Map)
        : <String, dynamic>{};
    update['enable'] = false;
    models['OlivOS_update_check'] = update;
    config['models'] = models;

    final temporary = File(
      '${configFile.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await temporary.writeAsString(
        '${const JsonEncoder.withIndent('  ').convert(config)}\n',
        flush: true,
      );
      try {
        await temporary.rename(configFile.path);
      } catch (_) {
        if (await configFile.exists()) {
          await configFile.delete();
        }
        await temporary.rename(configFile.path);
      }
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }

    cancellation?.throwIfCancelled();
    await LocalWebUiAuth.ensureAuthFile(
      path: paths.authPath,
      password: password,
    );
    cancellation?.throwIfCancelled();
  }
}
