import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../models/instance_profile.dart';
import '../models/network_settings.dart';
import 'local_environment.dart';
import 'network_client.dart';
import 'process_command.dart';

class LocalRuntimeException implements Exception {
  const LocalRuntimeException(this.message);

  final String message;

  @override
  String toString() => 'LocalRuntimeException: $message';
}

class LocalPackageInfo {
  const LocalPackageInfo({required this.name, required this.version});

  final String name;
  final String version;
}

typedef NetworkClientProvider = Future<http.Client> Function(
  NetworkSettings settings,
);

/// Manages uv, managed/system Python interpreters, per-instance venvs and
/// OlivOS dependency installation.
class LocalRuntimeManager {
  LocalRuntimeManager({
    ProcessExecutor? executor,
    NetworkClientProvider? clientProvider,
    bool? isWindows,
    bool? isMacOS,
    Abi? abi,
    this.uvExecutableOverride,
  }) : _executor = executor ?? runProcessCommand,
       _clientProvider = clientProvider ?? NetworkClientFactory.create,
       _isWindows = isWindows ?? Platform.isWindows,
       _isMacOS = isMacOS ?? Platform.isMacOS,
       _abi = abi ?? Abi.current();

  static const defaultManagedPython = '3.11';
  static const _uvDownloadBase =
      'https://github.com/astral-sh/uv/releases/latest/download/';

  final ProcessExecutor _executor;
  final NetworkClientProvider _clientProvider;
  final bool _isWindows;
  final bool _isMacOS;
  final Abi _abi;
  final String? uvExecutableOverride;

  /// Prepares the venv and installs dependencies for [config].
  ///
  /// Returns the venv Python executable path. Existing venv and matching
  /// dependency marker are reused unless [forceDependencies] is true.
  Future<String> prepareEnvironment({
    required LocalInstancePaths paths,
    required LocalInstanceConfig config,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    bool forceDependencies = false,
    void Function(String message)? onProgress,
  }) async {
    final proxyEndpoint = await resolveProxyEndpoint(network);
    final env = buildLocalInstanceEnvironment(
      directories: directories,
      network: network,
      proxyEndpoint: proxyEndpoint,
    );
    await Directory(paths.venvDirectory).create(recursive: true);
    final venvPython = paths.pythonExecutable(isWindows: _isWindows);

    if (!await File(venvPython).exists()) {
      onProgress?.call('Preparing Python environment');
      final uv = await _ensureUv(
        directories: directories,
        network: network,
        env: env,
        onProgress: onProgress,
      );
      final selection = config.python.trim().isEmpty
          ? managedPythonTag(defaultManagedPython)
          : config.python.trim();
      final managedVersion = managedPythonVersion(selection);
      if (managedVersion != null) {
        var concretePython = await _findInstalledManagedPython(
          directories,
          managedVersion,
        );
        if (concretePython == null) {
          onProgress?.call('Installing Python $managedVersion');
          try {
            await _runUv(uv, ['python', 'install', managedVersion], env: env);
          } on LocalRuntimeException {
            // On Windows under RedirectionGuard (e.g. launched elevated or
            // from an installer), uv can fail while creating its minor
            // version junction after the concrete patch directory is ready.
            concretePython = await _findInstalledManagedPython(
              directories,
              managedVersion,
            );
            if (concretePython == null) rethrow;
          }
          concretePython ??= await _findInstalledManagedPython(
            directories,
            managedVersion,
          );
        }
        // Prefer the concrete patch directory so venv creation never needs to
        // traverse uv's minor version junction/symlink.
        await _runUv(uv, [
          'venv',
          '--python',
          concretePython ?? managedVersion,
          '--python-preference',
          'only-managed',
          paths.venvDirectory,
        ], env: env);
      } else {
        await _runUv(uv, [
          'venv',
          '--python',
          selection,
          paths.venvDirectory,
        ], env: env);
      }
      if (!await File(venvPython).exists()) {
        throw LocalRuntimeException(
          'Python environment was not created: $venvPython',
        );
      }
    }

    await _ensureDependencies(
      paths: paths,
      config: config,
      directories: directories,
      network: network,
      venvPython: venvPython,
      env: env,
      force: forceDependencies,
      onProgress: onProgress,
    );
    return venvPython;
  }

  /// Locates a concrete managed CPython installation for [version] under the
  /// managed Python directory, ignoring uv's minor-version junction/symlink.
  Future<String?> _findInstalledManagedPython(
    LocalDirectories directories,
    String version,
  ) async {
    final root = Directory(p.join(directories.runtimes.path, 'python'));
    if (!await root.exists()) return null;
    final pattern = RegExp('^cpython-${RegExp.escape(version)}\\.(\\d+)-');
    final candidates = <({int patch, String name})>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      final match = pattern.firstMatch(name);
      if (match == null) continue;
      final patch = int.tryParse(match.group(1) ?? '') ?? 0;
      candidates.add((patch: patch, name: name));
    }
    candidates.sort((a, b) => b.patch.compareTo(a.patch));
    for (final candidate in candidates) {
      final directory = Directory(p.join(root.path, candidate.name));
      final executable = File(
        _isWindows
            ? p.join(directory.path, 'python.exe')
            : p.join(directory.path, 'bin', 'python3'),
      );
      if (await executable.exists()) return executable.path;
    }
    return null;
  }

  Future<({String uv, Map<String, String> env, String python})>
  _packageContext({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    required NetworkSettings network,
  }) async {
    final python = paths.pythonExecutable(isWindows: _isWindows);
    if (!await File(python).exists()) {
      throw LocalRuntimeException('Python environment is not ready: $python');
    }
    final proxyEndpoint = await resolveProxyEndpoint(network);
    final env = buildLocalInstanceEnvironment(
      directories: directories,
      network: network,
      proxyEndpoint: proxyEndpoint,
    );
    final uv = await _ensureUv(
      directories: directories,
      network: network,
      env: env,
      onProgress: null,
    );
    return (uv: uv, env: env, python: python);
  }

  Future<List<LocalPackageInfo>> listPackages({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
  }) async {
    final context = await _packageContext(
      paths: paths,
      directories: directories,
      network: network,
    );
    final output = await _runUv(context.uv, [
      'pip',
      'list',
      '--python',
      context.python,
      '--format',
      'json',
    ], env: context.env);
    try {
      final decoded = jsonDecode(output);
      if (decoded is! List) {
        throw const FormatException('Expected a JSON array');
      }
      final packages = <LocalPackageInfo>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final name = item['name'];
        final version = item['version'];
        if (name is String && version is String) {
          packages.add(LocalPackageInfo(name: name, version: version));
        }
      }
      packages.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      return packages;
    } catch (error) {
      throw LocalRuntimeException('Failed to parse package list: $error');
    }
  }

  Future<String> exportRequirements({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
  }) async {
    final context = await _packageContext(
      paths: paths,
      directories: directories,
      network: network,
    );
    return _runUv(context.uv, [
      'pip',
      'freeze',
      '--python',
      context.python,
    ], env: context.env);
  }

  Future<void> installPackage({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String specifier,
  }) async {
    final spec = specifier.trim();
    if (spec.isEmpty) {
      throw const LocalRuntimeException('Package specifier must not be empty');
    }
    final context = await _packageContext(
      paths: paths,
      directories: directories,
      network: network,
    );
    await _runUv(context.uv, [
      'pip',
      'install',
      '--python',
      context.python,
      spec,
    ], env: context.env);
  }

  Future<void> upgradePackage({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String specifier,
  }) async {
    final spec = specifier.trim();
    if (spec.isEmpty) {
      throw const LocalRuntimeException('Package specifier must not be empty');
    }
    final context = await _packageContext(
      paths: paths,
      directories: directories,
      network: network,
    );
    await _runUv(context.uv, [
      'pip',
      'install',
      '--python',
      context.python,
      '--upgrade',
      spec,
    ], env: context.env);
  }

  Future<void> uninstallPackage({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    NetworkSettings network = const NetworkSettings(),
    required String package,
  }) async {
    final name = package.trim();
    if (name.isEmpty) {
      throw const LocalRuntimeException('Package name must not be empty');
    }
    final context = await _packageContext(
      paths: paths,
      directories: directories,
      network: network,
    );
    await _runUv(context.uv, [
      'pip',
      'uninstall',
      '--python',
      context.python,
      name,
    ], env: context.env);
  }

  Future<void> _ensureDependencies({
    required LocalInstancePaths paths,
    required LocalInstanceConfig config,
    required LocalDirectories directories,
    required NetworkSettings network,
    required String venvPython,
    required Map<String, String> env,
    required bool force,
    void Function(String message)? onProgress,
  }) async {
    final markerFile = File(p.join(paths.venvDirectory, '.deps.json'));
    final requirement = buildSourceRequirement(
      config.sourceDir,
      isWindows: _isWindows,
    );
    if (!force && await markerFile.exists()) {
      try {
        final decoded = jsonDecode(await markerFile.readAsString());
        if (decoded is Map &&
            decoded['tag'] == config.tag &&
            decoded['sourceDir'] == config.sourceDir &&
            decoded['requirement'] == requirement) {
          return;
        }
      } catch (_) {
        // Invalid marker: reinstall below.
      }
    }
    onProgress?.call('Installing OlivOS dependencies');
    final uv = await _ensureUv(
      directories: directories,
      network: network,
      env: env,
      onProgress: null,
    );
    // setuptools/uv builds the project in place (egg-info/build), so install
    // from a temporary copy to keep the shared source snapshot pristine.
    final buildCopy = await _copySourceForInstall(
      source: Directory(config.sourceDir),
      cacheDirectory: directories.cache,
      tag: config.tag,
    );
    try {
      await _runUv(uv, [
        'pip',
        'install',
        '--python',
        venvPython,
        buildSourceRequirement(buildCopy.path, isWindows: _isWindows),
      ], env: env);
    } finally {
      try {
        await buildCopy.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup of the temporary build copy.
      }
    }
    await markerFile.writeAsString(
      jsonEncode(<String, Object?>{
        'tag': config.tag,
        'sourceDir': config.sourceDir,
        'requirement': requirement,
        'installedAt': DateTime.now().toUtc().toIso8601String(),
      }),
      flush: true,
    );
  }

  Future<Directory> _copySourceForInstall({
    required Directory source,
    required Directory cacheDirectory,
    required String tag,
  }) async {
    final buildRoot = Directory(p.join(cacheDirectory.path, 'build'));
    await buildRoot.create(recursive: true);
    final target = Directory(
      p.join(buildRoot.path, '$tag-${DateTime.now().microsecondsSinceEpoch}'),
    );
    await target.create(recursive: true);
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      final relative = p.relative(entity.path, from: source.path);
      final destinationPath = p.join(target.path, relative);
      if (entity is Directory) {
        await Directory(destinationPath).create(recursive: true);
      } else if (entity is File) {
        final destination = File(destinationPath);
        await destination.parent.create(recursive: true);
        await entity.copy(destination.path);
      }
    }
    return target;
  }

  Future<String> _ensureUv({
    required LocalDirectories directories,
    required NetworkSettings network,
    required Map<String, String> env,
    void Function(String message)? onProgress,
  }) async {
    if (uvExecutableOverride != null) return uvExecutableOverride!;
    final exeName = _isWindows ? 'uv.exe' : 'uv';
    final target = File(p.join(directories.runtimes.path, 'uv', exeName));
    if (await target.exists()) return target.path;

    onProgress?.call('Downloading uv');
    final asset = uvAssetName(
      isWindows: _isWindows,
      isMacOS: _isMacOS,
      abi: _abi,
    );
    final targetUri = Uri.parse('$_uvDownloadBase$asset');
    final client = await _clientProvider(network);
    try {
      final routes = network.downloadRoutes(targetUri);
      final attempts = <String>[];
      for (final route in routes) {
        try {
          final response = await client
              .get(route.uri)
              .timeout(const Duration(minutes: 15));
          if (response.statusCode != 200) {
            throw LocalRuntimeException('HTTP ${response.statusCode}');
          }
          await _extractUv(response.bodyBytes, asset, target);
          return target.path;
        } catch (error) {
          attempts.add('${route.id}: $error');
        }
      }
      throw LocalRuntimeException(
        'Failed to download uv. Attempts: ${attempts.join('; ')}',
      );
    } finally {
      client.close();
    }
  }

  Future<void> _extractUv(List<int> bytes, String asset, File target) async {
    await target.parent.create(recursive: true);
    if (asset.endsWith('.zip')) {
      final archive = ZipDecoder().decodeBytes(bytes);
      for (final entry in archive) {
        if (!entry.isFile) continue;
        if (p.basename(entry.name) == 'uv.exe') {
          await target.writeAsBytes(entry.content, flush: true);
          return;
        }
      }
      throw const LocalRuntimeException('uv binary not found in archive');
    }
    final tarBytes = GZipDecoder().decodeBytes(bytes);
    final archive = TarDecoder().decodeBytes(tarBytes);
    for (final entry in archive) {
      if (!entry.isFile) continue;
      if (p.basename(entry.name) == 'uv') {
        await target.writeAsBytes(entry.content, flush: true);
        if (!_isWindows) {
          final chmod = await _executor(
            ProcessCommand(
              executable: 'chmod',
              arguments: ['755', target.path],
            ),
          );
          if (chmod.exitCode != 0) {
            throw LocalRuntimeException('chmod uv failed: ${chmod.stderr}');
          }
        }
        return;
      }
    }
    throw const LocalRuntimeException('uv binary not found in archive');
  }

  Future<String> _runUv(
    String uv,
    List<String> arguments, {
    required Map<String, String> env,
    String? workingDirectory,
  }) async {
    final result = await _executor(
      ProcessCommand(
        executable: uv,
        arguments: arguments,
        workingDirectory: workingDirectory,
        environment: env,
      ),
    );
    if (result.exitCode != 0) {
      throw LocalRuntimeException(
        'uv ${arguments.join(' ')} failed: ${result.stderr}${result.stdout}',
      );
    }
    return '${result.stdout}';
  }
}

/// Recursively computes the size of [directory] in bytes.
Future<int> directorySizeBytes(Directory directory) async {
  if (!await directory.exists()) return 0;
  var total = 0;
  await for (final entity in directory.list(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is File) {
      try {
        total += await entity.length();
      } catch (_) {
        // Skip files that disappear or cannot be read.
      }
    }
  }
  return total;
}

/// Maps platform/architecture to the release asset name of uv.
String uvAssetName({
  required bool isWindows,
  required bool isMacOS,
  required Abi abi,
}) {
  final String arch;
  switch (abi) {
    case Abi.windowsX64:
    case Abi.linuxX64:
    case Abi.macosX64:
      arch = 'x86_64';
    case Abi.windowsArm64:
    case Abi.linuxArm64:
    case Abi.macosArm64:
      arch = 'aarch64';
    default:
      throw LocalRuntimeException('Unsupported architecture for uv: $abi');
  }
  if (isWindows) {
    return arch == 'x86_64'
        ? 'uv-x86_64-pc-windows-msvc.zip'
        : 'uv-aarch64-pc-windows-msvc.zip';
  }
  if (isMacOS) {
    return arch == 'x86_64'
        ? 'uv-x86_64-apple-darwin.tar.gz'
        : 'uv-aarch64-apple-darwin.tar.gz';
  }
  return arch == 'x86_64'
      ? 'uv-x86_64-unknown-linux-gnu.tar.gz'
      : 'uv-aarch64-unknown-linux-gnu.tar.gz';
}
