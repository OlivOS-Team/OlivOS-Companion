import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/data/local_bootstrap.dart';
import 'package:olivos_companion/data/process_command.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;

void main() {
  LocalInstancePaths pathsFor(Directory root) {
    return LocalInstancePaths(
      LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: p.join(root.path, 'sources', '1.0.8-beta.10'),
        instanceDir: p.join(root.path, 'instances', 'local-1'),
        port: 20480,
      ),
    );
  }

  test('prepare 写出引导脚本并通过 stdin 传递密码', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-bootstrap-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsFor(temp);
    final commands = <ProcessCommand>[];
    final bootstrap = LocalBootstrap(
      executor: (command) async {
        commands.add(command);
        return ProcessResult(1, 0, '${LocalBootstrap.successMarker}\n', '');
      },
    );

    await bootstrap.prepare(
      paths: paths,
      pythonExecutable: '/venv/bin/python',
      sourceDir: '/sources/1.0.8-beta.10',
      port: 20481,
      password: 'secret-password',
    );

    expect(commands, hasLength(1));
    final command = commands.single;
    expect(command.executable, '/venv/bin/python');
    expect(command.workingDirectory, paths.dataDirectory);
    expect(command.arguments, [
      '-u',
      paths.bootstrapScriptPath,
      '/sources/1.0.8-beta.10',
    ]);
    expect(command.stdinText, 'secret-password\n');
    final script = await File(paths.bootstrapScriptPath).readAsString();
    expect(script, contains(LocalBootstrap.successMarker));
    expect(script, isNot(contains('default_Conf')));
    expect(script, isNot(contains('basic.json')));
    expect(script, contains('config.json'));
    expect(script, contains('webui_auth.json'));
    expect(script, contains('authAPI.read_record'));
    expect(script, contains('authAPI.verify'));
    expect(script, contains('overwrite=True'));
    expect(Directory(paths.confDirectory).existsSync(), isTrue);
    expect(Directory(paths.logsDirectory).existsSync(), isTrue);
  });

  test('prepare 不生成也不改动已有的 basic.json', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-bootstrap-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsFor(temp);
    await Directory(paths.confDirectory).create(recursive: true);
    await File(paths.basicConfPath).writeAsString('{"custom":true}');
    final bootstrap = LocalBootstrap(
      executor: (_) async =>
          ProcessResult(1, 0, '${LocalBootstrap.successMarker}\n', ''),
    );

    await bootstrap.prepare(
      paths: paths,
      pythonExecutable: '/venv/bin/python',
      sourceDir: '/sources/1.0.8-beta.10',
      port: 20480,
      password: 'secret-password',
    );

    expect(await File(paths.basicConfPath).readAsString(), '{"custom":true}');
  });

  test('prepare 在脚本失败时抛出异常并带上 stderr', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-bootstrap-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsFor(temp);
    final bootstrap = LocalBootstrap(
      executor: (command) async => ProcessResult(1, 1, '', 'boom'),
    );

    await expectLater(
      bootstrap.prepare(
        paths: paths,
        pythonExecutable: '/venv/bin/python',
        sourceDir: '/sources/1.0.8-beta.10',
        port: 20480,
        password: 'secret-password',
      ),
      throwsA(
        isA<LocalBootstrapException>().having(
          (e) => e.message,
          'message',
          contains('boom'),
        ),
      ),
    );
  });

  test('prepare 拒绝越界端口', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-bootstrap-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsFor(temp);
    final bootstrap = LocalBootstrap(
      executor: (_) async => ProcessResult(1, 0, '', ''),
    );

    await expectLater(
      bootstrap.prepare(
        paths: paths,
        pythonExecutable: '/venv/bin/python',
        sourceDir: '/sources/1.0.8-beta.10',
        port: 0,
        password: 'secret-password',
      ),
      throwsArgumentError,
    );
  });

  test('generatePassword 生成 URL 安全且足够长的随机密码', () {
    final first = LocalBootstrap.generatePassword();
    final second = LocalBootstrap.generatePassword();

    expect(first.length, greaterThanOrEqualTo(24));
    expect(first, isNot(second));
    expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(first), isTrue);
  });

  test('resetWebUiPassword 通过 --reset-auth 脚本与 stdin 传递密码', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-bootstrap-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsFor(temp);
    final commands = <ProcessCommand>[];
    final bootstrap = LocalBootstrap(
      executor: (command) async {
        commands.add(command);
        return ProcessResult(1, 0, '${LocalBootstrap.resetAuthMarker}\n', '');
      },
    );

    await bootstrap.resetWebUiPassword(
      paths: paths,
      pythonExecutable: '/venv/bin/python',
      password: 'new-secret-password',
    );

    expect(commands, hasLength(1));
    final command = commands.single;
    expect(command.arguments, [
      '-u',
      paths.bootstrapScriptPath,
      paths.config.sourceDir,
      '--reset-auth',
    ]);
    expect(command.stdinText, 'new-secret-password\n');
    final script = await File(paths.bootstrapScriptPath).readAsString();
    expect(script, contains('--reset-auth'));
    expect(script, contains(LocalBootstrap.resetAuthMarker));
    expect(script, contains('force=False'));
    expect(script, isNot(contains('default_Conf')));
  });

  test('resetWebUiPassword 失败时抛出异常', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-bootstrap-');
    addTearDown(() => temp.delete(recursive: true));
    final paths = pathsFor(temp);
    final bootstrap = LocalBootstrap(
      executor: (_) async => ProcessResult(1, 1, '', 'reset boom'),
    );
    await expectLater(
      bootstrap.resetWebUiPassword(
        paths: paths,
        pythonExecutable: '/venv/bin/python',
        password: 'new-secret-password',
      ),
      throwsA(
        isA<LocalBootstrapException>().having(
          (e) => e.message,
          'message',
          contains('reset boom'),
        ),
      ),
    );
  });
}
