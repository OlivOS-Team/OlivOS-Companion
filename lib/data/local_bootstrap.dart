import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/local_instance_paths.dart';
import 'process_command.dart';

/// Generates the initial OlivOS configuration and WebUI credentials.
class LocalBootstrap {
  LocalBootstrap({ProcessExecutor? executor})
    : _executor = executor ?? runProcessCommand;

  static const successMarker = 'OLIVOS_COMPANION_BOOTSTRAP_OK';
  static const _passwordLength = 32;

  final ProcessExecutor _executor;

  /// Prepares `conf/basic.json`, `conf/config.json` and `conf/webui_auth.json`.
  ///
  /// Existing files are preserved except that the WebUI port is updated to
  /// match [port]. An existing WebUI auth file is kept when it matches
  /// [password]; otherwise it is reset so taking over an old data directory
  /// uses the password managed by Companion.
  Future<void> prepare({
    required LocalInstancePaths paths,
    required String pythonExecutable,
    required String sourceDir,
    required int port,
    required String password,
    String? language,
    Map<String, String>? environment,
  }) async {
    if (port <= 0 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'Port out of range');
    }
    await Directory(paths.confDirectory).create(recursive: true);
    await Directory(paths.logsDirectory).create(recursive: true);
    final scriptFile = File(paths.bootstrapScriptPath);
    await scriptFile.writeAsString(localBootstrapScript, flush: true);

    final result = await _executor(
      ProcessCommand(
        executable: pythonExecutable,
        arguments: ['-u', scriptFile.path, sourceDir, '$port', language ?? ''],
        workingDirectory: paths.dataDirectory,
        environment: environment,
        stdinText: '$password\n',
      ),
    );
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

/// Runs inside the instance venv. Kept in sync with OlivOS `bootDataAPI` and
/// `webUI.authAPI` (scrypt auth record).
const localBootstrapScript = r'''
import json
import sys
from pathlib import Path


def _load_or_create_basic(conf_dir):
    from OlivOS.core.boot import bootDataAPI

    basic_path = conf_dir / 'basic.json'
    data = None
    if basic_path.exists():
        try:
            data = json.loads(basic_path.read_text(encoding='utf-8'))
        except Exception:
            data = None
    if not isinstance(data, dict):
        data = json.loads(json.dumps(bootDataAPI.default_Conf))
    models = data.get('models')
    if isinstance(models, dict):
        for model in models.values():
            if isinstance(model, dict) and model.get('type') == 'webUI':
                server = model.setdefault('server', {})
                if isinstance(server, dict):
                    server['port'] = int(sys.argv[2])
    basic_path.write_text(
        json.dumps(data, ensure_ascii=False, indent=4),
        encoding='utf-8',
    )


def _ensure_patch(conf_dir):
    patch_path = conf_dir / 'config.json'
    if not patch_path.exists():
        patch_path.write_text(
            json.dumps({'system': {'name': 'OlivOS'}}, ensure_ascii=False, indent=4),
            encoding='utf-8',
        )


def _ensure_auth(conf_dir):
    auth_path = conf_dir / 'webui_auth.json'
    password = sys.stdin.readline().rstrip('\r\n') if sys.stdin is not None else ''
    if not password:
        return
    from OlivOS.webUI import authAPI

    if auth_path.exists():
        try:
            record = authAPI.read_record(str(auth_path))
            if authAPI.verify(password, record):
                return
        except Exception:
            pass
    record = authAPI.password_record(password)
    authAPI.write_record(str(auth_path), record, overwrite=True)


def main():
    source_dir = sys.argv[1]
    language = sys.argv[3] if len(sys.argv) > 3 else ''
    if source_dir and source_dir not in sys.path:
        sys.path.insert(0, source_dir)
    data_dir = Path.cwd()
    conf_dir = data_dir / 'conf'
    conf_dir.mkdir(parents=True, exist_ok=True)
    import OlivOS  # noqa: F401  (initializes paths/constants)

    basic_path = conf_dir / 'basic.json'
    _load_or_create_basic(conf_dir)
    if language:
        try:
            data = json.loads(basic_path.read_text(encoding='utf-8'))
            system = data.setdefault('system', {})
            if isinstance(system, dict):
                system['language'] = language
            basic_path.write_text(
                json.dumps(data, ensure_ascii=False, indent=4),
                encoding='utf-8',
            )
        except Exception:
            pass
    _ensure_patch(conf_dir)
    _ensure_auth(conf_dir)
    print('OLIVOS_COMPANION_BOOTSTRAP_OK')


if __name__ == '__main__':
    main()
''';
