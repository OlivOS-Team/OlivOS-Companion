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
import 'pypy_runtime.dart';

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
    this.pypyManifestLoader,
    this.pypyAssetLoader,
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
  final Future<PypyManifest> Function()? pypyManifestLoader;
  final Future<List<int>> Function(String asset)? pypyAssetLoader;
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
    final requestedPypyVersion = managedPypyVersion(selection);
    var venvExists = await File(venvPython).exists();
    final sourceExtras = dependencyExtrasForSource(
      sourceDir: config.sourceDir,
      isWindows: _isWindows,
    );
    PypyManifest? pypyManifest;
    String? pypyPlatform;
    var isPypy = false;
    if (requestedPypyVersion != null) {
      if (!managedPypyVersions.contains(requestedPypyVersion)) {
        throw LocalRuntimeException(
          'Unsupported managed PyPy version: $requestedPypyVersion',
        );
      }
      pypyManifest = await _loadPypyManifest();
      if (pypyManifest.pypyVersion != requestedPypyVersion) {
        throw LocalRuntimeException(
          'PyPy manifest version mismatch: $requestedPypyVersion',
        );
      }
      pypyPlatform = _resolvePypyPlatformKey();
      isPypy = true;
    }
    if (venvExists &&
        await _venvMismatchesSelection(
          paths: paths,
          directories: directories,
          selection: selection,
          managedVersion: managedVersion,
          requestedPypyVersion: requestedPypyVersion,
          pypyManifest: pypyManifest,
        )) {
      await _removeVenvDirectory(paths);
      venvExists = false;
    }
    if (requestedPypyVersion == null &&
        venvExists &&
        await venvUsesPypy(paths)) {
      pypyManifest = await _loadPypyManifest();
      pypyPlatform = _resolvePypyPlatformKey();
      isPypy = true;
    }
    final depsReady =
        !forceDependencies &&
        await _depsMarkerCurrent(
          paths,
          config,
          sourceExtras,
          pypyManifest: isPypy ? pypyManifest : null,
          pythonSelection: selection,
        );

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
      if (requestedPypyVersion != null) {
        final manifest = pypyManifest!;
        final platformKey = pypyPlatform!;
        progress?.start(
          LocalDeploymentStep.downloadPython,
          progress: 0,
          detail: 'PyPy ${manifest.pypyVersion}',
        );
        var concretePython = await _findInstalledManagedPypy(
          directories,
          manifest,
          platformKey,
        );
        if (concretePython == null) {
          concretePython = await _installManagedPypy(
            directories: directories,
            network: network,
            manifest: manifest,
            platformKey: platformKey,
            progress: progress,
            cancellation: cancellation,
          );
          cancellation?.throwIfCancelled();
        } else {
          progress?.update(
            LocalDeploymentStep.downloadPython,
            progress: 1,
            detail: _pypyRuntimeDetail(manifest),
          );
        }
        managedPythonDetail = _pypyRuntimeDetail(manifest);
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
      } else if (managedVersion != null) {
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
      if (requestedPypyVersion == null &&
          managedVersion == null &&
          await venvUsesPypy(paths)) {
        pypyManifest = await _loadPypyManifest();
        pypyPlatform = _resolvePypyPlatformKey();
        isPypy = true;
      }
      progress?.complete(
        LocalDeploymentStep.createVenv,
        detail:
            managedPythonDetail ??
            (isPypy && pypyManifest != null
                ? _pypyRuntimeDetail(pypyManifest)
                : selection),
      );
    } else {
      if (requestedPypyVersion != null) {
        final manifest = pypyManifest!;
        final platformKey = pypyPlatform!;
        var concretePython = await _findInstalledManagedPypy(
          directories,
          manifest,
          platformKey,
        );
        if (concretePython == null) {
          progress?.start(
            LocalDeploymentStep.downloadPython,
            progress: 0,
            detail: 'PyPy ${manifest.pypyVersion}',
          );
          concretePython = await _installManagedPypy(
            directories: directories,
            network: network,
            manifest: manifest,
            platformKey: platformKey,
            progress: progress,
            cancellation: cancellation,
          );
          cancellation?.throwIfCancelled();
        }
        managedPythonDetail = _pypyRuntimeDetail(manifest);
        progress?.complete(
          LocalDeploymentStep.downloadPython,
          detail: managedPythonDetail,
        );
        progress?.complete(
          LocalDeploymentStep.createVenv,
          detail: managedPythonDetail,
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

    if (isPypy) {
      final manifest = pypyManifest!;
      try {
        await ensurePypyCompatExtracted(
          directories: directories,
          manifest: manifest,
          assetLoader: pypyAssetLoader,
        );
      } on PypyAssetException catch (error) {
        throw LocalRuntimeException(error.message);
      }
      env['PYYAML_FORCE_LIBYAML'] = '0';
    }

    if (!depsReady) {
      progress?.start(LocalDeploymentStep.installDependencies);
      await _ensureDependencies(
        paths: paths,
        config: config,
        directories: directories,
        network: network,
        venvPython: venvPython,
        env: env,
        uv: uv!,
        sourceExtras: sourceExtras,
        pypyManifest: isPypy ? pypyManifest : null,
        pypyPlatform: isPypy ? pypyPlatform : null,
        pythonSelection: selection,
        progress: progress,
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

  Future<PypyManifest> _loadPypyManifest() async {
    try {
      return await (pypyManifestLoader ?? loadBundledPypyManifest)();
    } on PypyAssetException catch (error) {
      throw LocalRuntimeException(error.message);
    } catch (error) {
      throw LocalRuntimeException('Failed to load PyPy manifest: $error');
    }
  }

  String _resolvePypyPlatformKey() {
    try {
      return pypyPlatformKey(
        isWindows: _isWindows,
        isMacOS: _isMacOS,
        abi: _abi,
      );
    } on PypyAssetException catch (error) {
      throw LocalRuntimeException(error.message);
    }
  }

  String _pypyRuntimeDetail(PypyManifest manifest) {
    return 'PyPy ${manifest.pypyVersion}';
  }

  Future<String?> _findInstalledManagedPypy(
    LocalDirectories directories,
    PypyManifest manifest,
    String platformKey,
  ) async {
    final root = Directory(pypyRuntimeRootPath(directories));
    if (!await root.exists()) return null;
    final directory = Directory(
      p.join(root.path, manifest.runtimeDirectoryName(platformKey)),
    );
    if (!await directory.exists()) return null;
    final executable = File(
      pypyRuntimeExecutablePath(directories, manifest, platformKey),
    );
    return await executable.exists() ? executable.path : null;
  }

  Future<String> _installManagedPypy({
    required LocalDirectories directories,
    required NetworkSettings network,
    required PypyManifest manifest,
    required String platformKey,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final PypyRuntimePlatform platform;
    try {
      platform = manifest.runtimePlatformFor(platformKey);
    } on PypyAssetException catch (error) {
      throw LocalRuntimeException(error.message);
    }
    final detail = _pypyRuntimeDetail(manifest);
    final client = await _clientProvider(network);
    try {
      progress?.update(
        LocalDeploymentStep.downloadPython,
        progress: 0.04,
        detail: detail,
      );
      final bytes = await _downloadBytes(
        client: client,
        target: platform.url,
        network: network,
        headers: const <String, String>{'User-Agent': 'OlivOS-Companion'},
        timeout: const Duration(minutes: 15),
        failurePrefix: 'Failed to download $detail',
        cancellation: cancellation,
        onProgress: (fraction, received, total, bytesPerSecond) {
          progress?.update(
            LocalDeploymentStep.downloadPython,
            progress: fraction == null
                ? null
                : 0.04 + 0.78 * fraction.clamp(0.0, 1.0),
            detail:
                '$detail · ${formatProgressTransfer(received, total, bytesPerSecond: bytesPerSecond)}',
          );
        },
      );
      cancellation?.throwIfCancelled();
      if (platform.size > 0 && bytes.length != platform.size) {
        throw LocalRuntimeException('$detail archive size mismatch');
      }
      final actualDigest = sha256.convert(bytes).toString().toLowerCase();
      if (actualDigest != platform.sha256.toLowerCase()) {
        throw LocalRuntimeException('$detail archive checksum mismatch');
      }
      progress?.update(
        LocalDeploymentStep.downloadPython,
        progress: 0.86,
        detail: detail,
      );
      final pypyRoot = Directory(pypyRuntimeRootPath(directories));
      await pypyRoot.create(recursive: true);
      final finalDirectory = Directory(
        p.join(pypyRoot.path, manifest.runtimeDirectoryName(platformKey)),
      );
      final finalExecutable = pypyRuntimeExecutablePath(
        directories,
        manifest,
        platformKey,
      );
      if (await File(finalExecutable).exists()) return finalExecutable;
      final tempDirectory = await Directory(
        p.join(
          pypyRoot.path,
          '.tmp-pypy-${manifest.pypyVersion}-${DateTime.now().microsecondsSinceEpoch}',
        ),
      ).create(recursive: true);
      try {
        cancellation?.throwIfCancelled();
        await extractPypyArchive(
          archiveBytes: bytes,
          archiveName: platform.archive,
          topDir: platform.topDir,
          targetDirectory: tempDirectory,
          isWindows: _isWindows,
        );
        cancellation?.throwIfCancelled();
        if (!_isWindows) {
          await _chmodTree(tempDirectory.path, 'u+rwX,go+rX', cancellation);
          final binDirectory = Directory(p.join(tempDirectory.path, 'bin'));
          if (await binDirectory.exists()) {
            await _chmodTree(binDirectory.path, 'u+rwx,go+rx', cancellation);
          }
        }
        final tempExecutable = File(
          p.join(tempDirectory.path, platform.python),
        );
        if (!await tempExecutable.exists()) {
          throw LocalRuntimeException(
            'PyPy archive did not contain ${platform.python}',
          );
        }
        if (await finalDirectory.exists()) {
          try {
            await tempDirectory.delete(recursive: true);
          } catch (_) {
            // Best-effort cleanup; another process installed it first.
          }
        } else {
          await tempDirectory.rename(finalDirectory.path);
        }
      } on PypyAssetException catch (error) {
        throw LocalRuntimeException(error.message);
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
          'PyPy installation is incomplete: $finalExecutable',
        );
      }
      progress?.update(
        LocalDeploymentStep.downloadPython,
        progress: 0.99,
        detail: detail,
      );
      return finalExecutable;
    } finally {
      client.close();
    }
  }

  Future<void> _chmodTree(
    String path,
    String mode,
    LocalOperationCancellation? cancellation,
  ) async {
    final result = await _executor(
      ProcessCommand(
        executable: 'chmod',
        arguments: ['-R', mode, path],
        cancellation: cancellation,
      ),
    );
    cancellation?.throwIfCancelled();
    if (result.exitCode != 0) {
      throw LocalRuntimeException(
        'Failed to mark PyPy executable: ${result.stderr}',
      );
    }
  }

  Future<String> _ensurePypyWheelhouse({
    required LocalDirectories directories,
    required NetworkSettings network,
    required PypyManifest manifest,
    required String platformKey,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final PypyWheelhousePlatform platform;
    try {
      platform = manifest.wheelhousePlatformFor(platformKey);
    } on PypyAssetException catch (error) {
      throw LocalRuntimeException(error.message);
    }
    final cacheRoot = Directory(
      pypyWheelhouseCacheRootPath(directories, manifest),
    );
    final targetDirectory = Directory(
      pypyWheelhouseDirectoryPath(directories, manifest, platformKey),
    );
    final marker = File(p.join(targetDirectory.path, '.complete'));
    if (await marker.exists()) return targetDirectory.path;
    await cacheRoot.create(recursive: true);
    final archiveFile = File(pypyWheelhouseArchivePath(directories, manifest));
    List<int>? bytes;
    if (await archiveFile.exists()) {
      try {
        final cached = await archiveFile.readAsBytes();
        final validSize =
            manifest.wheelhouse.size <= 0 ||
            cached.length == manifest.wheelhouse.size;
        final validHash =
            sha256.convert(cached).toString().toLowerCase() ==
            manifest.wheelhouse.sha256;
        if (validSize && validHash) {
          bytes = cached;
        } else {
          await archiveFile.delete();
        }
      } catch (_) {
        try {
          await archiveFile.delete();
        } catch (_) {
          // Ignore cache cleanup errors.
        }
      }
    }
    if (bytes == null) {
      final client = await _clientProvider(network);
      try {
        progress?.update(
          LocalDeploymentStep.installDependencies,
          detail: 'PyPy 依赖包',
        );
        bytes = await _downloadBytes(
          client: client,
          target: manifest.wheelhouse.url,
          network: network,
          headers: const <String, String>{'User-Agent': 'OlivOS-Companion'},
          timeout: const Duration(minutes: 15),
          failurePrefix: 'Failed to download PyPy wheelhouse',
          cancellation: cancellation,
          onProgress: (fraction, received, total, bytesPerSecond) {
            progress?.update(
              LocalDeploymentStep.installDependencies,
              detail:
                  'PyPy 依赖包 · ${formatProgressTransfer(received, total, bytesPerSecond: bytesPerSecond)}',
            );
          },
        );
      } finally {
        client.close();
      }
      cancellation?.throwIfCancelled();
      if (manifest.wheelhouse.size > 0 &&
          bytes.length != manifest.wheelhouse.size) {
        throw const LocalRuntimeException(
          'PyPy wheelhouse archive size mismatch',
        );
      }
      final digest = sha256.convert(bytes).toString().toLowerCase();
      if (digest != manifest.wheelhouse.sha256) {
        throw const LocalRuntimeException(
          'PyPy wheelhouse archive checksum mismatch',
        );
      }
      await archiveFile.writeAsBytes(bytes, flush: true);
    }
    final staging = Directory(
      p.join(
        cacheRoot.path,
        '.tmp-wheelhouse-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      await extractPypyWheelhouse(
        archiveBytes: bytes,
        platform: platform,
        targetDirectory: staging,
      );
      if (await targetDirectory.exists()) {
        await targetDirectory.delete(recursive: true);
      }
      await staging.rename(targetDirectory.path);
      await marker.writeAsString(manifest.wheelhouse.sha256, flush: true);
      return targetDirectory.path;
    } on PypyAssetException catch (error) {
      throw LocalRuntimeException(error.message);
    } finally {
      if (await staging.exists()) {
        try {
          await staging.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
  }

  Future<bool> _depsMarkerCurrent(
    LocalInstancePaths paths,
    LocalInstanceConfig config,
    List<String> sourceExtras, {
    PypyManifest? pypyManifest,
    String? pythonSelection,
  }) async {
    final markerFile = File(p.join(paths.venvDirectory, '.deps.json'));
    if (!await markerFile.exists()) return false;
    final requirement = buildSourceRequirement(
      config.sourceDir,
      extras: sourceExtras,
    );
    try {
      final decoded = jsonDecode(await markerFile.readAsString());
      if (decoded is! Map) return false;
      if (decoded['tag'] != config.tag ||
          decoded['sourceDir'] != config.sourceDir ||
          decoded['requirement'] != requirement) {
        return false;
      }
      if (pypyManifest != null) {
        return decoded['implementation'] == 'PyPy' &&
            decoded['pythonVersion'] == pypyManifest.pythonVersion &&
            decoded['pythonSelection'] == pythonSelection &&
            decoded['manifestVersion'] == pypyManifest.versionLabel &&
            decoded['compatHash'] == pypyManifest.compat.sha256 &&
            decoded['wheelhouseArchiveHash'] == pypyManifest.wheelhouse.sha256;
      }
      if (decoded['implementation'] == 'PyPy') return false;
      final recordedSelection = decoded['pythonSelection'];
      if (recordedSelection is String &&
          pythonSelection != null &&
          recordedSelection != pythonSelection) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Whether the existing venv was created for a different interpreter than
  /// the currently selected [selection].
  ///
  /// Reusing a venv across CPython versions (or across CPython and PyPy) leaves
  /// a mismatched launcher and `pyvenv.cfg` behind. On Windows that breaks
  /// multiprocessing handle inheritance: spawned workers receive invalid queue
  /// semaphore handles and fail with `queue.Full` / WinError 5. This also
  /// covers switching between managed and system interpreters.
  Future<bool> _venvMismatchesSelection({
    required LocalInstancePaths paths,
    required LocalDirectories directories,
    required String selection,
    required String? managedVersion,
    required String? requestedPypyVersion,
    PypyManifest? pypyManifest,
  }) async {
    final configFile = File(p.join(paths.venvDirectory, 'pyvenv.cfg'));
    if (!await configFile.exists()) return false;
    final Map<String, String> parsed;
    try {
      parsed = _parsePyvenvConfig(await configFile.readAsString());
    } catch (_) {
      return false;
    }
    final implementation = (parsed['implementation'] ?? '')
        .trim()
        .toLowerCase();
    final isPypyVenv = implementation == 'pypy';
    final venvVersion =
        _majorMinor(parsed['version_info']) ??
        _majorMinor(parsed['version']) ??
        _majorMinor(parsed['python-version']);
    if (requestedPypyVersion != null) {
      if (!isPypyVenv) return true;
      final target = _majorMinor(pypyManifest?.pythonVersion);
      if (venvVersion != null && target != null && venvVersion != target) {
        return true;
      }
      return false;
    }
    if (managedVersion != null) {
      if (isPypyVenv) return true;
      final target = managedVersion.trim();
      if (venvVersion != null && venvVersion != target) return true;
      return false;
    }
    // 系统解释器选择：保留由已有 venv 的 pyvenv.cfg 识别系统 PyPy 的行为；
    // 其它系统解释器不能复用托管 CPython 环境的 venv，也不应跨不同系统
    // 解释器目录复用。
    if (isPypyVenv) return false;
    final home = parsed['home']?.trim();
    if (home == null || home.isEmpty) return false;
    final managedPythonRoot = p.join(directories.runtimes.path, 'python');
    if (_isWithinDirectory(managedPythonRoot, home)) return true;
    final trimmedSelection = selection.trim();
    if (p.isAbsolute(trimmedSelection)) {
      final expectedHome = p.dirname(trimmedSelection);
      if (!_isSamePath(expectedHome, home)) return true;
    }
    return false;
  }

  Future<void> _removeVenvDirectory(LocalInstancePaths paths) async {
    final directory = Directory(paths.venvDirectory);
    if (!await directory.exists()) return;
    try {
      await directory.delete(recursive: true);
    } on FileSystemException catch (error) {
      throw LocalRuntimeException(
        'Python environment does not match the selected interpreter and could '
        'not be removed: ${error.message}',
      );
    }
  }

  Map<String, String> _parsePyvenvConfig(String content) {
    final result = <String, String>{};
    for (final line in const LineSplitter().convert(content)) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final index = trimmed.indexOf('=');
      if (index <= 0) continue;
      result[trimmed.substring(0, index).trim().toLowerCase()] = trimmed
          .substring(index + 1)
          .trim();
    }
    return result;
  }

  String? _majorMinor(String? value) {
    if (value == null) return null;
    final match = RegExp(r'^(\d+\.\d+)').firstMatch(value.trim());
    return match?.group(1);
  }

  bool _isWithinDirectory(String root, String path) {
    final normalizedRoot = p.normalize(root);
    final normalizedPath = p.normalize(path);
    if (_isWindows) {
      return p.isWithin(
        normalizedRoot.toLowerCase(),
        normalizedPath.toLowerCase(),
      );
    }
    return p.isWithin(normalizedRoot, normalizedPath);
  }

  bool _isSamePath(String first, String second) {
    final left = p.normalize(first);
    final right = p.normalize(second);
    return _isWindows
        ? left.toLowerCase() == right.toLowerCase()
        : left == right;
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
    required NetworkSettings network,
    required String venvPython,
    required Map<String, String> env,
    required String uv,
    required List<String> sourceExtras,
    PypyManifest? pypyManifest,
    String? pypyPlatform,
    String? pythonSelection,
    LocalDeploymentProgressSink? progress,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final markerFile = File(p.join(paths.venvDirectory, '.deps.json'));
    final requirement = buildSourceRequirement(
      config.sourceDir,
      extras: sourceExtras,
    );
    String? pypyWheelhouseDir;
    if (pypyManifest != null) {
      pypyWheelhouseDir = await _ensurePypyWheelhouse(
        directories: directories,
        network: network,
        manifest: pypyManifest,
        platformKey: pypyPlatform ?? _resolvePypyPlatformKey(),
        progress: progress,
        cancellation: cancellation,
      );
    }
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
          if (pypyWheelhouseDir != null) ...<String>[
            '--find-links',
            pypyWheelhouseDir,
          ],
          buildSourceRequirement(buildCopy.path, extras: sourceExtras),
        ],
        env: env,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      if (pypyManifest != null) {
        for (final supplement in pypyManifest.supplements) {
          cancellation?.throwIfCancelled();
          await _runUv(
            uv,
            [
              'pip',
              'install',
              '--python',
              venvPython,
              if (supplement.noDeps) '--no-deps',
              supplement.requirement,
            ],
            env: env,
            cancellation: cancellation,
          );
        }
        cancellation?.throwIfCancelled();
      }
    } finally {
      try {
        await buildCopy.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup of the temporary build copy.
      }
    }
    final marker = <String, Object?>{
      'tag': config.tag,
      'sourceDir': config.sourceDir,
      'requirement': requirement,
      'installedAt': DateTime.now().toUtc().toIso8601String(),
    };
    if (pypyManifest != null) {
      marker.addAll(<String, Object?>{
        'implementation': 'PyPy',
        'pythonVersion': pypyManifest.pythonVersion,
        'pythonSelection': pythonSelection ?? config.python,
        'manifestVersion': pypyManifest.versionLabel,
        'compatHash': pypyManifest.compat.sha256,
        'wheelhouseArchiveHash': pypyManifest.wheelhouse.sha256,
      });
    } else {
      marker.addAll(<String, Object?>{
        'implementation': 'CPython',
        'pythonSelection': pythonSelection ?? config.python,
      });
    }
    await markerFile.writeAsString(jsonEncode(marker), flush: true);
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
