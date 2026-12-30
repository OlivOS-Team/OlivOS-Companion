import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/local_instance_paths.dart';
import '../core/process_output_decoder.dart';
import '../models/instance_profile.dart';
import 'auth_service.dart';

/// Reads version metadata for local instances without logging into WebUI or
/// calling the local HTTP interface.
///
/// Source instances parse `OlivOS/core/info/infoAPI.py`; release instances run
/// their CLI executable with `--version` (which exits before booting OlivOS).
class InstanceVersionFetcher {
  InstanceVersionFetcher({
    AuthService? authService,
    this.remoteTimeout = const Duration(seconds: 3),
    // Frozen PyInstaller CLI builds extract their runtime before answering
    // `--version`, which already takes several seconds on Windows; a 5 second
    // limit made background refreshes time out and keep stale version data.
    this.localCommandTimeout = const Duration(seconds: 30),
    bool? isWindows,
    this.localCommandRunner,
  }) : _authService = authService ?? AuthService(),
       _isWindows = isWindows ?? Platform.isWindows;

  final AuthService _authService;
  final Duration remoteTimeout;
  final Duration localCommandTimeout;
  final bool _isWindows;
  final Future<String?> Function(String executable, String workingDirectory)?
  localCommandRunner;

  /// Fetches version info for either a remote or a local instance.
  Future<OlivOSVersion?> fetch(InstanceProfile profile) async {
    if (profile.isLocal) return _fetchLocal(profile);
    return _authService.fetchVersion(
      baseUrl: profile.baseUrl,
      timeout: remoteTimeout,
    );
  }

  Future<OlivOSVersion?> _fetchLocal(InstanceProfile profile) async {
    final config = profile.local;
    if (config == null) return null;
    if (config.isRelease) {
      return _fetchLocalRelease(config);
    }
    return _fetchLocalSource(config.sourceDir);
  }

  Future<OlivOSVersion?> _fetchLocalSource(String sourceDir) async {
    final trimmed = sourceDir.trim();
    if (trimmed.isEmpty) return null;
    final file = File(p.join(trimmed, 'OlivOS', 'core', 'info', 'infoAPI.py'));
    try {
      if (!await file.exists()) return null;
      return parseSourceInfoApi(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  Future<OlivOSVersion?> _fetchLocalRelease(LocalInstanceConfig config) async {
    final paths = LocalInstancePaths(config);
    final configured = config.executablePath?.trim();
    final executable = configured != null && configured.isNotEmpty
        ? configured
        : paths.releaseExecutablePath(isWindows: _isWindows);
    try {
      if (!await File(executable).exists()) return null;
      final runner = localCommandRunner;
      final output = runner != null
          ? await runner(executable, paths.root)
          : await _runVersionCommand(executable, paths.root);
      if (output == null) return null;
      return parseCliVersionOutput(output);
    } catch (_) {
      return null;
    }
  }

  Future<String?> _runVersionCommand(
    String executable,
    String workingDirectory,
  ) async {
    final environment = <String, String>{
      ...Platform.environment,
      'PYTHONUTF8': '1',
      'PYTHONIOENCODING': 'utf-8',
    };
    String? cwd;
    try {
      if (await Directory(workingDirectory).exists()) {
        cwd = workingDirectory;
      }
    } catch (_) {
      cwd = null;
    }
    final Process process;
    try {
      process = await Process.start(
        executable,
        const <String>['--version'],
        workingDirectory: cwd,
        environment: environment,
      );
    } catch (_) {
      return null;
    }
    final stdoutFuture = process.stdout.fold<List<int>>(
      <int>[],
      (buffer, chunk) => buffer..addAll(chunk),
    );
    final stderrFuture = process.stderr.drain<void>();
    try {
      final exitCode = await process.exitCode.timeout(localCommandTimeout);
      final stdoutBytes = await stdoutFuture.timeout(localCommandTimeout);
      await stderrFuture.timeout(localCommandTimeout);
      if (exitCode != 0) return null;
      return _decodeProcessOutput(stdoutBytes);
    } on TimeoutException {
      process.kill();
      return null;
    } catch (_) {
      process.kill();
      return null;
    }
  }
}

String _decodeProcessOutput(Object? output) {
  if (output is String) return output;
  if (output is List<int>) return decodeProcessOutputBytes(output);
  return '';
}

/// Parses `OlivOS_Version`, `OlivOS_SVN`, and `OlivOS_Version_Slogan` from
/// `OlivOS/core/info/infoAPI.py` without executing Python.
OlivOSVersion? parseSourceInfoApi(String content) {
  String? stringValue(String name) {
    final match = RegExp(
      '^\\s*$name\\s*=\\s*([\'"])(.*?)\\1\\s*(?:#.*)?\$',
      multiLine: true,
    ).firstMatch(content);
    return match?.group(2);
  }

  final versionBase = stringValue('OlivOS_Version');
  final svnMatch = RegExp(
    r'^\s*OlivOS_SVN\s*=\s*(\d+)',
    multiLine: true,
  ).firstMatch(content);
  final svn = svnMatch?.group(1);
  if (versionBase == null || versionBase.trim().isEmpty) return null;
  if (svn == null || svn.isEmpty) return null;
  final version = '${versionBase.trim()}($svn)';
  final rawSlogan = stringValue('OlivOS_Version_Slogan')?.trim() ?? '';
  return OlivOSVersion(
    version: version,
    slogan: rawSlogan.isEmpty ? null : rawSlogan,
  );
}

/// Parses the `--version` output `OlivOS 1.0.9(309) - 肃正协议`.
OlivOSVersion? parseCliVersionOutput(String output) {
  for (final rawLine in output.split(RegExp(r'\r?\n'))) {
    var line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('OlivOS ')) {
      line = line.substring('OlivOS '.length).trim();
    }
    final match = RegExp(r'^(.*?\(\d+\))(?:\s+-\s+(.*))?$').firstMatch(line);
    if (match == null) continue;
    final version = match.group(1)?.trim() ?? '';
    if (version.isEmpty) continue;
    final slogan = match.group(2)?.trim() ?? '';
    return OlivOSVersion(
      version: version,
      slogan: slogan.isEmpty ? null : slogan,
    );
  }
  return null;
}
