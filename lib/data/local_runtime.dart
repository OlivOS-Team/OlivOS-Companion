import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/local_instance_paths.dart';
import '../core/local_paths.dart';
import '../models/instance_profile.dart';
import '../models/local_deployment_progress.dart';
import '../models/network_settings.dart';
import 'local_environment.dart';
import 'managed_python.dart';
import 'local_operation_cancellation.dart';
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

  static const defaultManagedPython = defaultManagedPythonVersion;
  static const _uvDownloadBase =
      'https://github.com/astral-sh/uv/releases/latest/download/';
  static const _uvReleaseApi =
      'https://api.github.com/repos/astral-sh/uv/releases/latest';
  static const _pythonApiBase =
      'https://api.github.com/repos/astral-sh/python-build-standalone';
  // python-build-standalone dropped Python 3.10 from its latest release;
  // 20261009 is the last release that still ships 3.10 builds.
  static const _pythonReleaseFallbackTags = <String, String>{
    '3.10': '20261009',
  };

  final ProcessExecutor _executor;
  final NetworkClientProvider _clientProvider;
  final bool _isWindows;
  final bool _isMacOS;
  final Abi _abi;
  final String? uvExecutableOverride;
  final Map<String, Future<String>> _uvEnsureOperations =
      <String, Future<String>>{};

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
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final proxyEndpoint = await resolveProxyEndpoint(network);
    cancellation?.throwIfCancelled();
    final env = buildLocalInstanceEnvironment(
      directories: directories,
      network: network,
      proxyEndpoint: proxyEndpoint,
    );
    await Directory(paths.venvDirectory).create(recursive: true);
    final venvPython = paths.pythonExecutable(isWindows: _isWindows);
    final selection = config.python.trim().isEmpty
        ? managedPythonTag(defaultManagedPython)
        : config.python.trim();
    final managedVersion = managedPythonVersion(selection);
    final venvExists = await File(venvPython).exists();
    final sourceExtras = dependencyExtrasForSource(
      sourceDir: config.sourceDir,
      isWindows: _isWindows,
    );
    final depsReady =
        !forceDependencies &&
        await _depsMarkerCurrent(paths, config, sourceExtras);

    String? uv;
    if (!venvExists || !depsReady) {
      progress?.start(LocalDeploymentStep.prepareUv, progress: 0, detail: 'uv');
      uv = await _ensureUv(
        directories: directories,
        network: network,
        env: env,
        cancellation: cancellation,
        onProgress: (fraction, received, total, bytesPerSecond) {
          progress?.update(
            LocalDeploymentStep.prepareUv,
            progress: fraction == null ? null : 0.85 * fraction,
            detail:
                'uv · ${formatProgressTransfer(received, total, bytesPerSecond: bytesPerSecond)}',
          );
        },
      );
      cancellation?.throwIfCancelled();
      progress?.complete(LocalDeploymentStep.prepareUv, detail: 'uv');
    } else {
      progress?.complete(LocalDeploymentStep.prepareUv, detail: 'uv');
    }

    String? managedPythonDetail;
    if (!venvExists) {
      if (managedVersion != null) {
        progress?.start(
          LocalDeploymentStep.downloadPython,
          progress: 0,
          detail: 'Python $managedVersion',
        );
        var concretePython = await _findInstalledManagedPython(
          directories,
          managedVersion,
        );
        if (concretePython == null) {
          concretePython = await _installManagedPython(
            directories: directories,
            network: network,
            version: managedVersion,
            progress: progress,
            cancellation: cancellation,
          );
          cancellation?.throwIfCancelled();
        } else {
          progress?.update(
            LocalDeploymentStep.downloadPython,
            progress: 1,
            detail: _managedPythonDetail(concretePython, managedVersion),
          );
        }
        managedPythonDetail = _managedPythonDetail(
          concretePython,
          managedVersion,
        );
        progress?.complete(
          LocalDeploymentStep.downloadPython,
          detail: managedPythonDetail,
        );
        progress?.start(
          LocalDeploymentStep.createVenv,
          detail: managedPythonDetail,
        );
        await _runUv(
          uv!,
          ['venv', '--python', concretePython, paths.venvDirectory],
          env: env,
          cancellation: cancellation,
        );
        cancellation?.throwIfCancelled();
      } else {
        progress?.start(LocalDeploymentStep.createVenv, detail: selection);
        await _runUv(
          uv!,
          ['venv', '--python', selection, paths.venvDirectory],
          env: env,
          cancellation: cancellation,
        );
        cancellation?.throwIfCancelled();
      }
      if (!await File(venvPython).exists()) {
        throw LocalRuntimeException(
          'Python environment was not created: $venvPython',
        );
      }
      progress?.complete(
        LocalDeploymentStep.createVenv,
        detail: managedPythonDetail ?? selection,
      );
    } else {
      if (managedVersion != null) {
        final concretePython = await _findInstalledManagedPython(
          directories,
          managedVersion,
        );
        managedPythonDetail = _managedPythonDetail(
          concretePython,
          managedVersion,
        );
        progress?.complete(
          LocalDeploymentStep.downloadPython,
          detail: managedPythonDetail,
        );
      }
      progress?.complete(
        LocalDeploymentStep.createVenv,
        detail: managedPythonDetail ?? selection,
      );
    }

    if (managedVersion != null) {
      final concretePython = await _findInstalledManagedPython(
        directories,
        managedVersion,
      );
      if (concretePython != null) {
        await _normalizeVenvConfig(
          paths: paths,
          concretePython: concretePython,
        );
      }
    }

    if (!depsReady) {
      progress?.start(LocalDeploymentStep.installDependencies);
      await _ensureDependencies(
        paths: paths,
        config: config,
        directories: directories,
        venvPython: venvPython,
        env: env,
        uv: uv!,
        sourceExtras: sourceExtras,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      progress?.complete(LocalDeploymentStep.installDependencies);
    } else {
      progress?.complete(LocalDeploymentStep.installDependencies);
    }
    return venvPython;
  }

  String _managedPythonDetail(String? executable, String version) {
    if (executable == null) return 'Python $version';
    final match = RegExp(r'python-(\d+\.\d+\.\d+)')
        .firstMatch(executable.replaceAll('\\', '/'));
    return match != null ? 'Python ${match.group(1)}' : 'Python $version';
  }

  Future<bool> _depsMarkerCurrent(
    LocalInstancePaths paths,
    LocalInstanceConfig config,
    List<String> sourceExtras,
  ) async {
    final markerFile = File(p.join(paths.venvDirectory, '.deps.json'));
    if (!await markerFile.exists()) return false;
    final requirement = buildSourceRequirement(
      config.sourceDir,
      extras: sourceExtras,
    );
    try {
      final decoded = jsonDecode(await markerFile.readAsString());
      return decoded is Map &&
          decoded['tag'] == config.tag &&
          decoded['sourceDir'] == config.sourceDir &&
          decoded['requirement'] == requirement;
    } catch (_) {
      return false;
    }
  }

  /// Locates a concrete managed CPython installation for [version] under the
  /// managed Python directory, ignoring uv's minor-version junction/symlink.
  Future<String?> _findInstalledManagedPython(
    LocalDirectories directories,
    String version,
  ) async {
    final root = Directory(p.join(directories.runtimes.path, 'python'));
    if (!await root.exists()) return null;
    final patterns = [
      RegExp('^python-${RegExp.escape(version)}\\.(\\d+)\$'),
      RegExp('^cpython-${RegExp.escape(version)}\\.(\\d+)-'),
    ];
    final candidates = <({int patch, String name})>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      RegExpMatch? match;
      for (final pattern in patterns) {
        match = pattern.firstMatch(name);
        if (match != null) break;
      }
      if (match == null) continue;
      final patch = int.tryParse(match.group(1) ?? '') ?? 0;
      candidates.add((patch: patch, name: name));
    }
    candidates.sort((a, b) => b.patch.compareTo(a.patch));
    for (final candidate in candidates) {
      final directory = Directory(p.join(root.path, candidate.name));
      final executable = File(_managedPythonExecutable(directory.path));
      if (await executable.exists()) return executable.path;
    }
    return null;
  }

  String _managedPythonExecutable(String directoryPath) {
    return _isWindows
        ? p.join(directoryPath, 'python.exe')
        : p.join(directoryPath, 'bin', 'python3');
  }

  /// Ensures `pyvenv.cfg` points at the concrete patch directory instead of
  /// any uv minor-version junction/symlink left by earlier versions.
  Future<void> _normalizeVenvConfig({
    required LocalInstancePaths paths,
    required String concretePython,
  }) async {
    final configFile = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
    if (!await configFile.exists()) return;
    final content = await configFile.readAsString();
    final homeDirectory = p.dirname(concretePython);
    final homePattern = RegExp(r'^home[ \t]*=[^\r\n]*', multiLine: true);
    final updated = homePattern.hasMatch(content)
        ? content.replaceFirst(homePattern, 'home = $homeDirectory')
        : 'home = $homeDirectory\n$content';
    if (updated != content) {
      await configFile.writeAsString(updated, flush: true);
    }
  }

  Map<String, String> get _pythonApiHeaders => const <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'OlivOS-Companion',
  };

  /// Downloads and installs a concrete python-build-standalone distribution
  /// without using uv's managed-Python directory or minor-version links.
  Future<String> _installManagedPython({
    required LocalDirectories directories,
    required NetworkSettings network,
    required String version,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final client = await _clientProvider(network);
    try {
      progress?.update(
        LocalDeploymentStep.downloadPython,
        progress: 0.01,
        detail: 'Python $version',
      );
      final release = await _fetchPythonRelease(
        client: client,
        network: network,
        version: version,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      final asset = selectManagedPythonAsset(
        release: release,
        version: version,
        isWindows: _isWindows,
        isMacOS: _isMacOS,
        abi: _abi,
      );
      if (asset == null) {
        throw LocalRuntimeException(
          'No Python $version build available for this platform',
        );
      }
      progress?.update(
        LocalDeploymentStep.downloadPython,
        progress: 0.04,
        detail: 'Python ${asset.version}',
      );
      final bytes = await _downloadBytes(
        client: client,
        target: asset.url,
        network: network,
        headers: const <String, String>{'User-Agent': 'OlivOS-Companion'},
        timeout: const Duration(minutes: 15),
        failurePrefix: 'Failed to download Python ${asset.version}',
        cancellation: cancellation,
        onProgress: (fraction, received, total, bytesPerSecond) {
          progress?.update(
            LocalDeploymentStep.downloadPython,
            progress: fraction == null
                ? null
                : 0.04 + 0.78 * fraction.clamp(0.0, 1.0),
            detail:
                'Python ${asset.version} · '
                '${formatProgressTransfer(received, total, bytesPerSecond: bytesPerSecond)}',
          );
        },
      );
      final expectedDigest = asset.sha256Digest;
      if (expectedDigest != null) {
        progress?.update(
          LocalDeploymentStep.downloadPython,
          progress: 0.83,
          detail: 'Python ${asset.version}',
        );
        final actualDigest = sha256.convert(bytes).toString();
        if (actualDigest.toLowerCase() != expectedDigest.toLowerCase()) {
          throw LocalRuntimeException(
            'Python ${asset.version} archive checksum mismatch',
          );
        }
      }
      progress?.update(
        LocalDeploymentStep.downloadPython,
        progress: 0.86,
        detail: 'Python ${asset.version}',
      );
      final pythonRoot = Directory(p.join(directories.runtimes.path, 'python'));
      await pythonRoot.create(recursive: true);
      final finalDirectory = Directory(
        p.join(pythonRoot.path, asset.directoryName),
      );
      final finalExecutable = _managedPythonExecutable(finalDirectory.path);
      if (await File(finalExecutable).exists()) return finalExecutable;
      final tempDirectory = await Directory(
        p.join(
          pythonRoot.path,
          '.tmp-python-${asset.version}-${DateTime.now().microsecondsSinceEpoch}',
        ),
      ).create(recursive: true);
      try {
        cancellation?.throwIfCancelled();
        await extractManagedPythonArchive(
          archiveBytes: bytes,
          targetDirectory: tempDirectory,
          isWindows: _isWindows,
        );
        cancellation?.throwIfCancelled();
        if (!_isWindows) {
          final chmod = await _executor(
            ProcessCommand(
              executable: 'chmod',
              arguments: ['-R', 'u+rwX,go+rX', tempDirectory.path],
              cancellation: cancellation,
            ),
          );
          cancellation?.throwIfCancelled();
          if (chmod.exitCode != 0) {
            throw LocalRuntimeException(
              'Failed to mark Python executable: ${chmod.stderr}',
            );
          }
          final binDirectory = Directory(p.join(tempDirectory.path, 'bin'));
          if (await binDirectory.exists()) {
            final binChmod = await _executor(
              ProcessCommand(
                executable: 'chmod',
                arguments: ['-R', 'u+rwx,go+rx', binDirectory.path],
                cancellation: cancellation,
              ),
            );
            cancellation?.throwIfCancelled();
            if (binChmod.exitCode != 0) {
              throw LocalRuntimeException(
                'Failed to mark Python binaries executable: ${binChmod.stderr}',
              );
            }
          }
        }
        final tempExecutable = _managedPythonExecutable(tempDirectory.path);
        if (!await File(tempExecutable).exists()) {
          throw LocalRuntimeException(
            'Python archive did not contain ${p.basename(tempExecutable)}',
          );
        }
        if (await Directory(finalDirectory.path).exists()) {
          try {
            await tempDirectory.delete(recursive: true);
          } catch (_) {
            // Best-effort cleanup; another process installed it first.
          }
        } else {
          await tempDirectory.rename(finalDirectory.path);
        }
      } finally {
        if (await tempDirectory.exists()) {
          try {
            await tempDirectory.delete(recursive: true);
          } catch (_) {
            // Best-effort cleanup.
          }
        }
      }
      if (!await File(finalExecutable).exists()) {
        throw LocalRuntimeException(
          'Python installation is incomplete: $finalExecutable',
        );
      }
      progress?.update(
        LocalDeploymentStep.downloadPython,
        progress: 0.99,
        detail: 'Python ${asset.version}',
      );
      return finalExecutable;
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> _fetchPythonRelease({
    required http.Client client,
    required NetworkSettings network,
    required String version,
    LocalOperationCancellation? cancellation,
  }) async {
    final latest = await _fetchReleaseJson(
      client: client,
      network: network,
      target: Uri.parse('$_pythonApiBase/releases/latest'),
      cancellation: cancellation,
    );
    final hasLatestAsset =
        selectManagedPythonAsset(
          release: latest,
          version: version,
          isWindows: _isWindows,
          isMacOS: _isMacOS,
          abi: _abi,
        ) !=
        null;
    if (hasLatestAsset) return latest;
    final fallbackTag = _pythonReleaseFallbackTags[version];
    if (fallbackTag == null) return latest;
    return _fetchReleaseJson(
      client: client,
      network: network,
      target: Uri.parse('$_pythonApiBase/releases/tags/$fallbackTag'),
      cancellation: cancellation,
    );
  }

  Future<Map<String, dynamic>> _fetchReleaseJson({
    required http.Client client,
    required NetworkSettings network,
    required Uri target,
    LocalOperationCancellation? cancellation,
  }) async {
    final routes = network.downloadRoutes(target);
    final attempts = <String>[];
    for (final route in routes) {
      cancellation?.throwIfCancelled();
      try {
        final response = await client
            .get(route.uri, headers: _pythonApiHeaders)
            .timeout(const Duration(seconds: 180));
        cancellation?.throwIfCancelled();
        if (response.statusCode != 200) {
          attempts.add('${route.id}: HTTP ${response.statusCode}');
          continue;
        }
        try {
          final decoded = jsonDecode(utf8.decode(response.bodyBytes));
          if (decoded is Map) return Map<String, dynamic>.from(decoded);
          attempts.add('${route.id}: unexpected response');
        } catch (_) {
          attempts.add('${route.id}: invalid JSON');
        }
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (error) {
        attempts.add('${route.id}: $error');
      }
    }
    throw LocalRuntimeException(
      'Failed to resolve managed Python release. Attempts: '
      '${attempts.join('; ')}',
    );
  }

  Future<List<int>> _downloadBytes({
    required http.Client client,
    required Uri target,
    required NetworkSettings network,
    required Map<String, String> headers,
    required Duration timeout,
    required String failurePrefix,
    LocalOperationCancellation? cancellation,
    void Function(
      double? fraction,
      int received,
      int? total,
      double? bytesPerSecond,
    )?
    onProgress,
  }) async {
    final routes = network.downloadRoutes(target);
    final attempts = <String>[];
    for (final route in routes) {
      cancellation?.throwIfCancelled();
      try {
        final request = http.Request('GET', route.uri)..headers.addAll(headers);
        final response = await client.send(request).timeout(timeout);
        cancellation?.throwIfCancelled();
        if (response.statusCode != 200) {
          await response.stream.drain<void>();
          attempts.add('${route.id}: HTTP ${response.statusCode}');
          continue;
        }
        final total = response.contentLength;
        final builder = BytesBuilder(copy: false);
        var received = 0;
        var lastFraction = -1.0;
        var lastReportedBytes = 0;
        final stopwatch = Stopwatch()..start();
        double? speed() {
          final elapsed = stopwatch.elapsedMicroseconds;
          if (elapsed <= 0) return null;
          return received * 1000000 / elapsed;
        }

        await for (final chunk in response.stream.timeout(timeout)) {
          cancellation?.throwIfCancelled();
          builder.add(chunk);
          received += chunk.length;
          if (total != null && total > 0) {
            final fraction = (received / total).clamp(0.0, 1.0);
            if (fraction - lastFraction >= 0.01 || received == total) {
              lastFraction = fraction;
              onProgress?.call(fraction, received, total, speed());
            }
          } else if (received - lastReportedBytes >= 512 * 1024) {
            lastReportedBytes = received;
            onProgress?.call(null, received, null, speed());
          }
        }
        cancellation?.throwIfCancelled();
        if (received == 0) {
          attempts.add('${route.id}: empty response');
          continue;
        }
        if (total != null && total > 0 && lastFraction < 1) {
          onProgress?.call(1, received, total, speed());
        }
        stopwatch.stop();
        return builder.takeBytes();
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (error) {
        attempts.add('${route.id}: $error');
      }
    }
    throw LocalRuntimeException(
      '$failurePrefix. Attempts: ${attempts.join('; ')}',
    );
  }

  Future<({String uv, Map<String, String> env, String python})>
  _packageContext({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    required NetworkSettings network,
  }) async {
    final selection = paths.config.python.trim().isEmpty
        ? managedPythonTag(defaultManagedPython)
        : paths.config.python.trim();
    final managedVersion = managedPythonVersion(selection);
    if (managedVersion != null) {
      final concretePython = await _findInstalledManagedPython(
        directories,
        managedVersion,
      );
      if (concretePython != null) {
        await _normalizeVenvConfig(
          paths: paths,
          concretePython: concretePython,
        );
      }
    }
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
    required String venvPython,
    required Map<String, String> env,
    required String uv,
    required List<String> sourceExtras,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final markerFile = File(p.join(paths.venvDirectory, '.deps.json'));
    final requirement = buildSourceRequirement(
      config.sourceDir,
      extras: sourceExtras,
    );
    // setuptools/uv builds the project in place (egg-info/build), so install
    // from a temporary copy to keep the shared source snapshot pristine.
    final buildCopy = await _copySourceForInstall(
      source: Directory(config.sourceDir),
      cacheDirectory: directories.cache,
      tag: config.tag,
      cancellation: cancellation,
    );
    try {
      cancellation?.throwIfCancelled();
      await _runUv(
        uv,
        [
          'pip',
          'install',
          '--python',
          venvPython,
          buildSourceRequirement(buildCopy.path, extras: sourceExtras),
        ],
        env: env,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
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
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final buildRoot = Directory(p.join(cacheDirectory.path, 'build'));
    await buildRoot.create(recursive: true);
    final target = Directory(
      p.join(buildRoot.path, '$tag-${DateTime.now().microsecondsSinceEpoch}'),
    );
    await target.create(recursive: true);
    try {
      await for (final entity in source.list(
        recursive: true,
        followLinks: false,
      )) {
        cancellation?.throwIfCancelled();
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
      cancellation?.throwIfCancelled();
      return target;
    } on LocalInstanceCancelledException {
      try {
        await target.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup.
      }
      rethrow;
    }
  }

  Future<String> _ensureUv({
    required LocalDirectories directories,
    required NetworkSettings network,
    required Map<String, String> env,
    LocalOperationCancellation? cancellation,
    void Function(
      double? fraction,
      int received,
      int? total,
      double? bytesPerSecond,
    )?
    onProgress,
  }) async {
    if (uvExecutableOverride != null) return uvExecutableOverride!;
    final exeName = _isWindows ? 'uv.exe' : 'uv';
    final target = File(p.join(directories.runtimes.path, 'uv', exeName));
    final pending = _uvEnsureOperations[target.path];
    if (pending != null) return pending;
    final future = _ensureLatestUv(
      target: target,
      network: network,
      env: env,
      cancellation: cancellation,
      onProgress: onProgress,
    );
    _uvEnsureOperations[target.path] = future;
    try {
      return await future;
    } finally {
      if (identical(_uvEnsureOperations[target.path], future)) {
        _uvEnsureOperations.remove(target.path);
      }
    }
  }

  Future<String> _ensureLatestUv({
    required File target,
    required NetworkSettings network,
    required Map<String, String> env,
    LocalOperationCancellation? cancellation,
    void Function(
      double? fraction,
      int received,
      int? total,
      double? bytesPerSecond,
    )?
    onProgress,
  }) async {
    cancellation?.throwIfCancelled();
    final asset = uvAssetName(
      isWindows: _isWindows,
      isMacOS: _isMacOS,
      abi: _abi,
    );
    final exists = await target.exists();
    final localVersion = exists
        ? await _readUvVersion(target, env: env, cancellation: cancellation)
        : null;
    Uri? downloadUri;
    final client = await _clientProvider(network);
    try {
      try {
        final latest = await _fetchLatestUvRelease(
          client,
          asset,
          network: network,
          cancellation: cancellation,
        );
        cancellation?.throwIfCancelled();
        downloadUri = latest.url;
        if (exists &&
            localVersion != null &&
            !_isUvVersionNewer(latest.version, localVersion)) {
          return target.path;
        }
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (_) {
        if (exists) return target.path;
        // Without an existing binary, fall back to the latest download URL.
      }
      cancellation?.throwIfCancelled();
      final targetUri = downloadUri ?? Uri.parse('$_uvDownloadBase$asset');
      final List<int> bytes;
      try {
        bytes = await _downloadBytes(
          client: client,
          target: targetUri,
          network: network,
          headers: const <String, String>{},
          timeout: const Duration(minutes: 15),
          failurePrefix: 'Failed to download uv',
          cancellation: cancellation,
          onProgress: onProgress,
        );
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (_) {
        if (exists && await target.exists()) return target.path;
        rethrow;
      }
      cancellation?.throwIfCancelled();
      try {
        await _installUvBytes(bytes, asset, target, cancellation: cancellation);
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (_) {
        if (exists && await target.exists()) return target.path;
        rethrow;
      }
      return target.path;
    } finally {
      client.close();
    }
  }

  Future<({String version, Uri? url})> _fetchLatestUvRelease(
    http.Client client,
    String asset, {
    required NetworkSettings network,
    LocalOperationCancellation? cancellation,
  }) async {
    final routes = network.downloadRoutes(Uri.parse(_uvReleaseApi));
    final attempts = <String>[];
    Map<String, dynamic>? decoded;
    for (final route in routes) {
      cancellation?.throwIfCancelled();
      try {
        final response = await client
            .get(route.uri, headers: _pythonApiHeaders)
            .timeout(const Duration(seconds: 30));
        cancellation?.throwIfCancelled();
        if (response.statusCode != 200) {
          attempts.add('${route.id}: HTTP ${response.statusCode}');
          continue;
        }
        final parsed = jsonDecode(utf8.decode(response.bodyBytes));
        if (parsed is Map) {
          decoded = Map<String, dynamic>.from(parsed);
          break;
        }
        attempts.add('${route.id}: unexpected response');
      } on LocalInstanceCancelledException {
        rethrow;
      } catch (error) {
        attempts.add('${route.id}: $error');
      }
    }
    if (decoded == null) {
      throw LocalRuntimeException(
        'Failed to query latest uv release. Attempts: ${attempts.join('; ')}',
      );
    }
    final rawTag = decoded['tag_name'];
    if (rawTag is! String || rawTag.trim().isEmpty) {
      throw const LocalRuntimeException('Latest uv release has no tag');
    }
    final version = rawTag.trim().replaceFirst(RegExp(r'^[vV]'), '');
    Uri? url;
    final assets = decoded['assets'];
    if (assets is List) {
      for (final item in assets) {
        if (item is! Map || item['name'] != asset) continue;
        final rawUrl = item['browser_download_url'];
        if (rawUrl is String && rawUrl.isNotEmpty) {
          url = Uri.tryParse(rawUrl);
        }
        break;
      }
    }
    return (version: version, url: url);
  }

  Future<String?> _readUvVersion(
    File target, {
    required Map<String, String> env,
    LocalOperationCancellation? cancellation,
  }) async {
    try {
      final result = await _executor(
        ProcessCommand(
          executable: target.path,
          arguments: const ['--version'],
          environment: env,
          timeout: const Duration(seconds: 20),
          cancellation: cancellation,
        ),
      );
      if (result.exitCode != 0) return null;
      final match = RegExp(r'\buv\s+(\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?)')
          .firstMatch('${result.stdout}');
      return match?.group(1);
    } on LocalInstanceCancelledException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  bool _isUvVersionNewer(String candidate, String current) {
    final remote = _parseUvVersion(candidate);
    if (remote == null) return false;
    final local = _parseUvVersion(current);
    if (local == null) return true;
    for (var index = 0; index < 3; index++) {
      if (remote[index] != local[index]) {
        return remote[index] > local[index];
      }
    }
    return false;
  }

  List<int>? _parseUvVersion(String raw) {
    final match = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(raw);
    if (match == null) return null;
    return <int>[
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    ];
  }

  Future<void> _installUvBytes(
    List<int> bytes,
    String asset,
    File target, {
    LocalOperationCancellation? cancellation,
  }) async {
    await target.parent.create(recursive: true);
    final suffix = DateTime.now().microsecondsSinceEpoch;
    final staging = File('${target.path}.new-$suffix');
    final backup = File('${target.path}.old-$suffix');
    File? movedOriginal;
    try {
      await _extractUv(bytes, asset, staging, cancellation: cancellation);
      cancellation?.throwIfCancelled();
      if (await target.exists()) {
        await target.rename(backup.path);
        movedOriginal = backup;
      }
      await staging.rename(target.path);
      if (movedOriginal != null && await movedOriginal.exists()) {
        await movedOriginal.delete();
      }
    } catch (_) {
      if (await staging.exists()) {
        try {
          await staging.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      if (movedOriginal != null &&
          await movedOriginal.exists() &&
          !await target.exists()) {
        try {
          await movedOriginal.rename(target.path);
        } catch (_) {
          // Best-effort restore.
        }
      }
      rethrow;
    } finally {
      if (await staging.exists()) {
        try {
          await staging.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      if (movedOriginal != null && await movedOriginal.exists()) {
        try {
          await movedOriginal.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
  }

  Future<void> _extractUv(
    List<int> bytes,
    String asset,
    File target, {
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    await target.parent.create(recursive: true);
    if (asset.endsWith('.zip')) {
      final archive = ZipDecoder().decodeBytes(bytes);
      for (final entry in archive) {
        cancellation?.throwIfCancelled();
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
      cancellation?.throwIfCancelled();
      if (!entry.isFile) continue;
      if (p.basename(entry.name) == 'uv') {
        await target.writeAsBytes(entry.content, flush: true);
        if (!_isWindows) {
          final chmod = await _executor(
            ProcessCommand(
              executable: 'chmod',
              arguments: ['755', target.path],
              cancellation: cancellation,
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
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final result = await _executor(
      ProcessCommand(
        executable: uv,
        arguments: arguments,
        workingDirectory: workingDirectory,
        environment: env,
        cancellation: cancellation,
      ),
    );
    cancellation?.throwIfCancelled();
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
