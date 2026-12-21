import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/local_instance_paths.dart';
import 'local_operation_cancellation.dart';
import 'process_command.dart';

/// Prepares the initial OlivOS patch configuration and WebUI credentials.
class LocalBootstrap {
  LocalBootstrap({ProcessExecutor? executor})
    : _executor = executor ?? runProcessCommand;

  static const successMarker = 'OLIVOS_COMPANION_BOOTSTRAP_OK';
  static const resetAuthMarker = 'OLIVOS_COMPANION_RESET_AUTH_OK';
  static const _passwordLength = 32;

  final ProcessExecutor _executor;

  /// Prepares `conf/config.json` and `conf/webui_auth.json`.
  ///
  /// `conf/basic.json` is neither generated nor modified; if an instance
  /// already contains one, OlivOS continues to read it as before. An existing
  /// WebUI auth file is kept when it matches [password]; otherwise it is reset
  /// so taking over an old data directory uses the password managed by
  /// Companion.
  Future<void> prepare({
    required LocalInstancePaths paths,
    required String pythonExecutable,
    required String sourceDir,
    required int port,
    required String password,
    Map<String, String>? environment,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    if (port <= 0 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'Port out of range');
    }
    await Directory(paths.confDirectory).create(recursive: true);
    await Directory(paths.logsDirectory).create(recursive: true);
    final scriptFile = File(paths.bootstrapScriptPath);
    await scriptFile.writeAsString(localBootstrapScript, flush: true);
    cancellation?.throwIfCancelled();

    final result = await _executor(
      ProcessCommand(
        executable: pythonExecutable,
        arguments: ['-u', scriptFile.path, sourceDir],
        workingDirectory: paths.dataDirectory,
        environment: environment,
        stdinText: '$password\n',
        cancellation: cancellation,
      ),
    );
    cancellation?.throwIfCancelled();
    if (result.exitCode != 0 || !'${result.stdout}'.contains(successMarker)) {
      final stderrText = '${result.stderr}'.trim();
      final stdoutText = '${result.stdout}'.trim();
      throw LocalBootstrapException(
        'Failed to prepare OlivOS instance configuration '
        '(exit ${result.exitCode})'
        '${stderrText.isNotEmpty
            ? ': $stderrText'
            : stdoutText.isNotEmpty
            ? ': $stdoutText'
            : ''}',
      );
    }
  }

  /// Immediately overwrites `conf/webui_auth.json` via OlivOS `authAPI`.
  Future<void> resetWebUiPassword({
    required LocalInstancePaths paths,
    required String pythonExecutable,
    required String password,
    Map<String, String>? environment,
    LocalOperationCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    if (password.isEmpty) {
      throw const LocalBootstrapException('密码不能为空');
    }
    if (paths.config.sourceDir.trim().isEmpty) {
      throw const LocalBootstrapException('实例缺少 OlivOS 源码目录');
    }
    await Directory(paths.confDirectory).create(recursive: true);
    final scriptFile = File(paths.bootstrapScriptPath);
    await scriptFile.writeAsString(localBootstrapScript, flush: true);
    cancellation?.throwIfCancelled();
    final result = await _executor(
      ProcessCommand(
        executable: pythonExecutable,
        arguments: [
          '-u',
          scriptFile.path,
          paths.config.sourceDir,
          '--reset-auth',
        ],
        workingDirectory: paths.dataDirectory,
        environment: environment,
        stdinText: '$password\n',
        cancellation: cancellation,
      ),
    );
    cancellation?.throwIfCancelled();
    if (result.exitCode != 0 || !'${result.stdout}'.contains(resetAuthMarker)) {
      final stderrText = '${result.stderr}'.trim();
      final stdoutText = '${result.stdout}'.trim();
      throw LocalBootstrapException(
        'Failed to reset OlivOS WebUI credentials '
        '(exit ${result.exitCode})'
        '${stderrText.isNotEmpty
            ? ': $stderrText'
            : stdoutText.isNotEmpty
            ? ': $stdoutText'
            : ''}',
      );
    }
  }

  /// Generates a URL-safe random WebUI password (at least 8 characters).
  static String generatePassword() {
    final random = Random.secure();
    final bytes = List<int>.generate(
      _passwordLength,
      (_) => random.nextInt(256),
    );
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}

class LocalBootstrapException implements Exception {
  const LocalBootstrapException(this.message);

  final String message;

  @override
  String toString() => 'LocalBootstrapException: $message';
}

/// Runs inside the instance venv. Kept in sync with OlivOS `webUI.authAPI`
/// (scrypt auth record).
const localBootstrapScript = r'''
import json
import sys
from pathlib import Path


def _ensure_patch(conf_dir):
    patch_path = conf_dir / 'config.json'
    if not patch_path.exists():
        patch_path.write_text(
            json.dumps({'system': {'name': 'OlivOS'}}, ensure_ascii=False, indent=4),
            encoding='utf-8',
        )


def _ensure_auth(conf_dir, force=False):
    auth_path = conf_dir / 'webui_auth.json'
    password = sys.stdin.readline().rstrip('\r\n') if sys.stdin is not None else ''
    if not password:
        return
    from OlivOS.webUI import authAPI

    if not force and auth_path.exists():
        try:
            record = authAPI.read_record(str(auth_path))
            if authAPI.verify(password, record):
                return
        except Exception:
            pass
    record = authAPI.password_record(password)
    authAPI.write_record(str(auth_path), record, overwrite=True)


def main():
    source_dir = sys.argv[1] if len(sys.argv) > 1 else ''
    if source_dir and source_dir not in sys.path:
        sys.path.insert(0, source_dir)
    data_dir = Path.cwd()
    conf_dir = data_dir / 'conf'
    conf_dir.mkdir(parents=True, exist_ok=True)
    import OlivOS  # noqa: F401  (initializes paths/constants)

    if '--reset-auth' in sys.argv[2:]:
        _ensure_auth(conf_dir, force=True)
        print('OLIVOS_COMPANION_RESET_AUTH_OK')
        return

    _ensure_patch(conf_dir)
    _ensure_auth(conf_dir)
    print('OLIVOS_COMPANION_BOOTSTRAP_OK')


if __name__ == '__main__':
    main()
''';
