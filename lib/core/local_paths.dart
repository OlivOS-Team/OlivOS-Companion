import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/local_storage_settings.dart';
import 'app_paths.dart';

/// Effective local instance directories after applying user overrides.
class LocalDirectories {
  const LocalDirectories({
    required this.root,
    required this.sources,
    required this.instances,
    required this.runtimes,
    required this.cache,
  });

  final Directory root;
  final Directory sources;
  final Directory instances;
  final Directory runtimes;
  final Directory cache;

  Directory instanceDirectory(String instanceId) =>
      Directory(p.join(instances.path, instanceId));

  static Future<LocalDirectories> resolve(LocalStorageSettings settings) async {
    final root = await AppPaths.defaultLocalRootDirectory();

    Directory pick(String? override, String defaultName) {
      final trimmed = override?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        return Directory(trimmed);
      }
      return Directory(p.join(root.path, defaultName));
    }

    return LocalDirectories(
      root: root,
      sources: pick(settings.sourcesDir, 'sources'),
      instances: pick(settings.instancesDir, 'instances'),
      runtimes: pick(settings.runtimeDir, 'runtimes'),
      cache: pick(settings.cacheDir, 'cache'),
    );
  }
}
