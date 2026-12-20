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
  String? language,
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
    if (language != null && language.trim().isNotEmpty) ...[
      '--lang',
      language.trim(),
    ],
  ];
}

/// Arguments used to launch an official CLI release executable.
///
/// Frozen PyInstaller builds automatically start under the booter supervisor;
/// the working directory must be the instance data directory.
List<String> buildOlivOSReleaseStartArguments({String? language}) {
  return <String>[
    '--no-gui',
    '--basic-conf',
    './conf/basic.json',
    '--patch-conf',
    './conf/config.json',
    if (language != null && language.trim().isNotEmpty) ...[
      '--lang',
      language.trim(),
    ],
  ];
}

Map<String, String> _withOlivOSRuntimeEnvironment(
  Map<String, String> env, {
  required int port,
  String? language,
}) {
  env['OLIVOS_WEBUI_HOST'] = '127.0.0.1';
  env['OLIVOS_WEBUI_PORT'] = '$port';
  if (language != null && language.trim().isNotEmpty) {
    env['OLIVOS_LANGUAGE'] = language.trim();
  }
  return env;
}

/// Environment for a release CLI local instance.
Map<String, String> buildReleaseInstanceEnvironment({
  required LocalDirectories directories,
  NetworkSettings network = const NetworkSettings(),
  ProxyEndpoint? proxyEndpoint,
  required int port,
  String? language,
  Map<String, String> extra = const {},
}) {
  return _withOlivOSRuntimeEnvironment(
    buildLocalInstanceEnvironment(
      directories: directories,
      network: network,
      proxyEndpoint: proxyEndpoint,
      extra: extra,
    ),
    port: port,
    language: language,
  );
}

/// Environment for a source local instance.
Map<String, String> buildSourceInstanceEnvironment({
  required LocalDirectories directories,
  NetworkSettings network = const NetworkSettings(),
  ProxyEndpoint? proxyEndpoint,
  required int port,
  String? language,
  Map<String, String> extra = const {},
}) {
  return _withOlivOSRuntimeEnvironment(
    buildLocalInstanceEnvironment(
      directories: directories,
      network: network,
      proxyEndpoint: proxyEndpoint,
      extra: extra,
    ),
    port: port,
    language: language,
  );
}

/// Extras passed to `uv pip install` / `pip install` for a source tree.
List<String> dependencyExtrasForPlatform({required bool isWindows}) {
  return isWindows ? const ['win', 'extend'] : const ['extend'];
}

/// Builds the requirement specifier for installing an OlivOS source tree,
/// e.g. `D:\...\sources\1.0.8-beta.10[win,extend]`.
String buildSourceRequirement(String sourceDir, {required bool isWindows}) {
  final extras = dependencyExtrasForPlatform(isWindows: isWindows);
  return '$sourceDir[${extras.join(',')}]';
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

/// Placeholder used by UI code to split a python selection string.
String managedPythonTag(String version) => 'managed:$version';

String? managedPythonVersion(String selection) {
  final trimmed = selection.trim();
  if (!trimmed.startsWith('managed:')) return null;
  final version = trimmed.substring('managed:'.length).trim();
  return version.isEmpty ? null : version;
}

bool isSystemPythonSelection(String selection) =>
    managedPythonVersion(selection) == null && selection.trim().isNotEmpty;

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
