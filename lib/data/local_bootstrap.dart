import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/local_instance_paths.dart';
import 'local_operation_cancellation.dart';
import 'process_command.dart';

/// Prepares the initial OlivOS patch configuration.
///
/// WebUI credentials are managed separately by `LocalWebUiAuth`.
class LocalBootstrap {
  LocalBootstrap({ProcessExecutor? executor})
    : _executor = executor ?? runProcessCommand;

  static const successMarker = 'OLIVOS_COMPANION_BOOTSTRAP_OK';
  static const _passwordLength = 32;

  final ProcessExecutor _executor;

  /// Prepares `conf/config.json`.
  ///
  /// `conf/basic.json` is neither generated nor modified; if an instance
  /// already contains one, OlivOS continues to read it as before.
  Future<void> prepare({
    required LocalInstancePaths paths,
    required String pythonExecutable,
    required String sourceDir,
    required int port,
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

/// Runs inside the instance venv to create the minimal patch configuration.
const localBootstrapScript = r'''
import json
from pathlib import Path


def _ensure_patch(conf_dir):
    patch_path = conf_dir / 'config.json'
    if not patch_path.exists():
        patch_path.write_text(
            json.dumps({'system': {'name': 'OlivOS'}}, ensure_ascii=False, indent=4),
            encoding='utf-8',
        )


def main():
    data_dir = Path.cwd()
    conf_dir = data_dir / 'conf'
    conf_dir.mkdir(parents=True, exist_ok=True)
    _ensure_patch(conf_dir)
    print('OLIVOS_COMPANION_BOOTSTRAP_OK')


if __name__ == '__main__':
    main()
''';
