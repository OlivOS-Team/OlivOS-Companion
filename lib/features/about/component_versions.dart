import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:yaml/yaml.dart';

/// A locked dependency with the version that is actually built into the app.
class ComponentVersion {
  const ComponentVersion({
    required this.name,
    required this.version,
    required String dependency,
    bool? isDevDependency,
    this.gitCommit,
  }) : dependency = dependency,
       isDevDependency = isDevDependency ?? (dependency == 'direct dev');

  final String name;
  final String version;

  /// Pub's dependency scope, for example `direct main`, `transitive`, or
  /// `direct dev`.
  final String dependency;

  /// Whether the package is only reachable from development dependencies.
  final bool isDevDependency;

  /// Resolved commit for git dependencies such as the in-app WebView fork.
  final String? gitCommit;
}

/// Reads versions from the lockfile and dependency graph bundled as assets.
Future<List<ComponentVersion>> loadComponentVersions() async {
  final lockFile = await rootBundle.loadString('pubspec.lock');
  String? packageGraph;
  try {
    packageGraph = await rootBundle.loadString('.dart_tool/package_graph.json');
  } catch (_) {
    // Fall back to lockfile scopes when the generated graph is unavailable.
  }
  return parseComponentVersions(lockFile, packageGraphJson: packageGraph);
}

List<ComponentVersion> parseComponentVersions(
  String lockFile, {
  String? packageGraphJson,
}) {
  final document = loadYaml(lockFile);
  if (document is! Map) return const [];
  final packages = document['packages'];
  if (packages is! Map) return const [];

  final devOnlyPackages = packageGraphJson == null
      ? null
      : parseDevOnlyPackages(packageGraphJson);

  final components = <ComponentVersion>[];
  for (final entry in packages.entries) {
    final data = entry.value;
    if (data is! Map) continue;
    final version = data['version']?.toString().trim();
    if (version == null || version.isEmpty) continue;
    final name = entry.key.toString();
    final dependency = data['dependency']?.toString() ?? '';
    String? gitCommit;
    if (data['source']?.toString() == 'git') {
      final description = data['description'];
      if (description is Map) {
        gitCommit =
            _nonEmpty(description['resolved-ref']) ??
            _nonEmpty(description['ref']);
      }
    }
    components.add(
      ComponentVersion(
        name: name,
        version: version,
        dependency: dependency,
        isDevDependency: devOnlyPackages == null
            ? dependency == 'direct dev'
            : devOnlyPackages.contains(name),
        gitCommit: gitCommit,
      ),
    );
  }
  components.sort(
    (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
  );
  return components;
}

/// Computes packages unreachable from the root's runtime dependencies.
Set<String> parseDevOnlyPackages(String packageGraphJson) {
  final Object? decoded;
  try {
    decoded = jsonDecode(packageGraphJson);
  } catch (_) {
    return const <String>{};
  }
  if (decoded is! Map) return const <String>{};
  final rawPackages = decoded['packages'];
  if (rawPackages is! List) return const <String>{};

  final packages = <String, Map<String, dynamic>>{};
  for (final item in rawPackages) {
    if (item is! Map) continue;
    final name = item['name'];
    if (name is String) {
      packages[name] = Map<String, dynamic>.from(item);
    }
  }
  final roots = decoded['roots'];
  final rootName = roots is List && roots.isNotEmpty && roots.first is String
      ? roots.first as String
      : 'olivos_companion';
  final root = packages[rootName];
  if (root == null) return const <String>{};

  final rootDevDependencies = (root['devDependencies'] is List)
      ? (root['devDependencies'] as List).whereType<String>().toSet()
      : const <String>{};
  final release = <String>{};
  final pending = <String>[];
  final rootDependencies = root['dependencies'];
  if (rootDependencies is List) {
    for (final dependency in rootDependencies.whereType<String>()) {
      if (!rootDevDependencies.contains(dependency)) {
        pending.add(dependency);
      }
    }
  }
  while (pending.isNotEmpty) {
    final name = pending.removeLast();
    if (!release.add(name)) continue;
    final package = packages[name];
    if (package == null) continue;
    final dependencies = package['dependencies'];
    if (dependencies is List) {
      pending.addAll(dependencies.whereType<String>());
    }
  }

  return <String>{
    for (final name in packages.keys)
      if (name != rootName && !release.contains(name)) name,
  };
}

String? _nonEmpty(Object? value) {
  if (value == null) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}
