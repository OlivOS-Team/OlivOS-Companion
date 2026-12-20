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
    'UV_PYTHON_INSTALL_DIR': p.join(directories.runtimes.path, 'python'),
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
  // uv downloads managed Python from python-build-standalone releases; when a
  // proxy station is selected for source downloads, use it for uv as well.
  const pythonDownloadBase =
      'https://github.com/astral-sh/python-build-standalone/releases/download/';
  final pythonRoutes = network.downloadRoutes(Uri.parse(pythonDownloadBase));
  if (pythonRoutes.isNotEmpty && !pythonRoutes.first.isDirect) {
    env['UV_PYTHON_INSTALL_MIRROR'] = pythonRoutes.first.uri
        .toString()
        .replaceFirst(RegExp(r'/+$'), '');
  }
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
/// the relative config paths resolve inside that instance.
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
