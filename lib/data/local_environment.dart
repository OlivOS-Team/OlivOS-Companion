import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../models/network_settings.dart';
import 'network_client.dart';

/// Builds the environment overrides passed to all child processes belonging to
/// local instances (uv, Python, bootstrap and OlivOS itself).
Map<String, String> buildLocalInstanceEnvironment({
  required LocalDirectories directories,
  NetworkSettings network = const NetworkSettings(),
  ProxyEndpoint? proxyEndpoint,
  Map<String, String> extra = const {},
}) {
  final cachePath = directories.cache.path;
  final env = <String, String>{
    'PYTHONUTF8': '1',
    'PYTHONUNBUFFERED': '1',
    'PYTHONIOENCODING': 'utf-8',
    'UV_CACHE_DIR': p.join(cachePath, 'uv'),
    'PIP_CACHE_DIR': p.join(cachePath, 'pip'),
    'TMP': p.join(cachePath, 'tmp'),
    'TEMP': p.join(cachePath, 'tmp'),
    'TMPDIR': p.join(cachePath, 'tmp'),
    ...extra,
  };
  final endpoint = proxyEndpoint;
  if (endpoint != null) {
    final auth = endpoint.username != null
        ? '${Uri.encodeComponent(endpoint.username!)}'
              '${endpoint.password != null ? ':${Uri.encodeComponent(endpoint.password!)}' : ''}@'
        : '';
    final proxyUrl = 'http://$auth${endpoint.host}:${endpoint.port}';
    env['HTTP_PROXY'] = proxyUrl;
    env['HTTPS_PROXY'] = proxyUrl;
    env['ALL_PROXY'] = proxyUrl;
    env['NO_PROXY'] = network.proxyBypass;
    env['no_proxy'] = network.proxyBypass;
  }
  // uv is only used for venv creation and pip operations. Managed Python is
  // downloaded by Companion itself so uv never creates or uses junction-based
  // minor version links.
  final pypiIndex = network.pypiIndexUrl.trim();
  if (pypiIndex.isNotEmpty) {
    env['UV_DEFAULT_INDEX'] = pypiIndex;
    env['UV_INDEX_URL'] = pypiIndex;
    env['PIP_INDEX_URL'] = pypiIndex;
  }
  return env;
}

/// Arguments used to launch OlivOS for a local instance.
///
/// Callers must start the process with the instance data directory as cwd so
/// the relative config paths resolve inside that instance. `conf/basic.json`
/// is intentionally not generated: with that path missing, OlivOS uses the
/// running source version's built-in default configuration and applies only
/// `conf/config.json` overrides.
List<String> buildOlivOSStartArguments({
  required String sourceDir,
  required LocalInstancePaths paths,
}) {
  return <String>[
    '-u',
    p.join(sourceDir, 'main.py'),
    '--booter',
    '--no-gui',
    '--basic-conf',
    './conf/basic.json',
    '--patch-conf',
    './conf/config.json',
  ];
}

/// Arguments used to launch an official CLI release executable.
///
/// Frozen PyInstaller builds automatically start under the booter supervisor;
/// the working directory must be the instance data directory.
List<String> buildOlivOSReleaseStartArguments() {
  return <String>[
    '--no-gui',
    '--basic-conf',
    './conf/basic.json',
    '--patch-conf',
    './conf/config.json',
  ];
}

/// Environment for a release CLI local instance.
///
/// The WebUI endpoint and language follow the instance's OlivOS config
/// (basic.json/config.json), defaulting to 127.0.0.1:20480.
Map<String, String> buildReleaseInstanceEnvironment({
  required LocalDirectories directories,
  NetworkSettings network = const NetworkSettings(),
  ProxyEndpoint? proxyEndpoint,
  Map<String, String> extra = const {},
}) {
  return buildLocalInstanceEnvironment(
    directories: directories,
    network: network,
    proxyEndpoint: proxyEndpoint,
    extra: extra,
  );
}

/// Environment for a source local instance.
Map<String, String> buildSourceInstanceEnvironment({
  required LocalDirectories directories,
  NetworkSettings network = const NetworkSettings(),
  ProxyEndpoint? proxyEndpoint,
  Map<String, String> extra = const {},
}) {
  return buildLocalInstanceEnvironment(
    directories: directories,
    network: network,
    proxyEndpoint: proxyEndpoint,
    extra: extra,
  );
}

/// Extras passed to `uv pip install` / `pip install` for a source tree.
///
/// Older OlivOS snapshots declare Windows-only packages (pywin32) through a
/// `win` extra. Newer snapshots merge platform dependencies into the base
/// dependency list with environment markers, so only `extend` is needed.
/// Unreadable or unrecognized manifests keep the legacy `win` extra so older
/// snapshots and their existing `.deps.json` markers keep working.
List<String> dependencyExtrasForSource({
  required String sourceDir,
  required bool isWindows,
}) {
  if (!isWindows) return const ['extend'];
  return _sourceUsesMergedDependencyMatrix(sourceDir)
      ? const ['extend']
      : const ['win', 'extend'];
}

/// Builds the requirement specifier for installing an OlivOS source tree,
/// e.g. `D:\...\sources\1.0.8-beta.10[win,extend]` or
/// `/opt/.../sources/main@abc1234[extend]`.
String buildSourceRequirement(
  String sourceDir, {
  required List<String> extras,
}) {
  return '$sourceDir[${extras.join(',')}]';
}

bool _sourceUsesMergedDependencyMatrix(String sourceDir) {
  try {
    final manifest = File(p.join(sourceDir, 'pyproject.toml'));
    if (!manifest.existsSync()) return false;
    final content = manifest.readAsStringSync();
    if (content.trim().isEmpty) return false;
    return _pyprojectMergesPlatformDependencies(content);
  } catch (_) {
    return false;
  }
}

/// Returns true only for manifests that declare pywin32 in the base
/// `[project]` dependencies list and no longer define a `win` extra.
bool _pyprojectMergesPlatformDependencies(String content) {
  var section = '';
  var inProjectDependencies = false;
  var hasWinExtra = false;
  var hasPywin32Dependency = false;
  for (final rawLine in content.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      section = line.substring(1, line.length - 1).trim();
      inProjectDependencies = false;
      continue;
    }
    if (section == 'project.optional-dependencies') {
      if (RegExp(r'''^(?:win|"win"|'win')\s*=''').hasMatch(line)) {
        hasWinExtra = true;
      }
      continue;
    }
    if (section != 'project') continue;
    if (!inProjectDependencies) {
      final start = RegExp(r'^dependencies\s*=\s*\[').firstMatch(line);
      if (start == null) continue;
      inProjectDependencies = true;
      final rest = line.substring(start.end);
      if (_dependencyListContainsPywin32(rest)) {
        hasPywin32Dependency = true;
      }
      if (rest.contains(']')) inProjectDependencies = false;
    } else {
      if (_dependencyListContainsPywin32(line)) {
        hasPywin32Dependency = true;
      }
      if (RegExp(r'^\]\s*(?:#.*)?$').hasMatch(line)) {
        inProjectDependencies = false;
      }
    }
  }
  return !hasWinExtra && hasPywin32Dependency;
}

bool _dependencyListContainsPywin32(String line) {
  return RegExp(r'''["']pywin32(?![-A-Za-z0-9_])''').hasMatch(line);
}

const defaultManagedPythonVersion = '3.11';
const managedPythonVersions = <String>[
  '3.10',
  '3.11',
  '3.12',
  '3.13',
  '3.14',
  '3.15',
];

/// Managed PyPy runtime versions currently offered to local instances.
///
/// PyPy support is experimental and pinned to a single `pp73` ABI build for
/// now; see the PyPy plan under `.zcode/plans/`.
const defaultManagedPypyVersion = '7.3.23';
const managedPypyVersions = <String>['7.3.23'];

enum PythonRuntimeKind { cpython, pypy }

/// Placeholder used by UI code to split a python selection string.
String managedPythonTag(String version) => 'managed:$version';

String? managedPythonVersion(String selection) {
  final trimmed = selection.trim();
  if (!trimmed.startsWith('managed:')) return null;
  final version = trimmed.substring('managed:'.length).trim();
  return version.isEmpty ? null : version;
}

String managedPypyTag(String version) => 'pypy:$version';

String? managedPypyVersion(String selection) {
  final trimmed = selection.trim();
  if (!trimmed.startsWith('pypy:')) return null;
  final version = trimmed.substring('pypy:'.length).trim();
  return version.isEmpty ? null : version;
}

bool isPyPyPythonSelection(String selection) =>
    managedPypyVersion(selection) != null;

bool isSystemPythonSelection(String selection) =>
    managedPythonVersion(selection) == null &&
    managedPypyVersion(selection) == null &&
    selection.trim().isNotEmpty;

/// Removes orphaned PyInstaller `_MEI*` extraction directories.
Future<void> cleanupMeiTempDirectories(String dataDirectoryPath) async {
  final directory = Directory(dataDirectoryPath);
  if (!await directory.exists()) return;
  try {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('_MEI')) continue;
      try {
        await entity.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup; an active process may still own the directory.
      }
    }
  } catch (_) {
    // Best-effort cleanup.
  }
}
