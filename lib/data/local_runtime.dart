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
        onProgress?.call('Installing Python $managedVersion');
        await _runUv(uv, ['python', 'install', managedVersion], env: env);
        await _runUv(uv, [
          'venv',
          '--python',
          managedVersion,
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
    await _runUv(uv, [
      'pip',
      'install',
      '--python',
      venvPython,
      requirement,
    ], env: env);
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
              .timeout(const Duration(minutes: 5));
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

  Future<void> _runUv(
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
  }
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
