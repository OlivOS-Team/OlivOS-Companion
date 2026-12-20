import 'package:path/path.dart' as p;

import '../models/instance_profile.dart';

/// Absolute paths derived from a [LocalInstanceConfig].
class LocalInstancePaths {
  LocalInstancePaths(this.config);

  final LocalInstanceConfig config;

  String get root => config.instanceDir;

  String get dataDirectory => p.join(root, 'data');

  String get confDirectory => p.join(dataDirectory, 'conf');

  String get basicConfPath => p.join(confDirectory, 'basic.json');

  String get patchConfPath => p.join(confDirectory, 'config.json');

  String get authPath => p.join(confDirectory, 'webui_auth.json');

  String get venvDirectory => p.join(root, 'venv');

  String get runtimeDirectory => p.join(root, 'runtime');

  String get releaseMetadataPath => p.join(runtimeDirectory, 'metadata.json');

  String releaseExecutablePath({required bool isWindows}) {
    return p.join(runtimeDirectory, isWindows ? 'OlivOS.exe' : 'OlivOS');
  }

  String get logsDirectory => p.join(root, 'logs');

  String get logFilePath => p.join(logsDirectory, 'instance.log');

  String get bootstrapScriptPath => p.join(root, 'bootstrap.py');

  String pythonExecutable({required bool isWindows}) {
    return p.join(
      venvDirectory,
      isWindows ? 'Scripts' : 'bin',
      isWindows ? 'python.exe' : 'python',
    );
  }
}
