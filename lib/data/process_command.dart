import 'dart:io';

import '../core/process_output_decoder.dart';
import 'local_operation_cancellation.dart';

/// Runs a child process with captured UTF-8 output and optional stdin.
///
/// `Process.run` does not support stdin, while bootstrap/config scripts need
/// to receive the generated WebUI password without putting it in argv.
typedef ProcessExecutor = Future<ProcessResult> Function(
  ProcessCommand command,
);

class ProcessCommand {
  const ProcessCommand({
    required this.executable,
    required this.arguments,
    this.workingDirectory,
    this.environment,
    this.stdinText,
    this.timeout = const Duration(minutes: 15),
    this.cancellation,
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String>? environment;
  final String? stdinText;
  final Duration timeout;
  final LocalOperationCancellation? cancellation;
}

Future<ProcessResult> runProcessCommand(ProcessCommand command) async {
  final cancellation = command.cancellation;
  cancellation?.throwIfCancelled();
  final process = await Process.start(
    command.executable,
    command.arguments,
    workingDirectory: command.workingDirectory,
    environment: command.environment,
  );
  void killProcess() {
    try {
      process.kill();
    } catch (_) {
      // Process already exited.
    }
  }

  cancellation?.addListener(killProcess);
  try {
    final stdoutFuture = process.stdout.fold<List<int>>(
      <int>[],
      (buffer, chunk) => buffer..addAll(chunk),
    );
    final stderrFuture = process.stderr.fold<List<int>>(
      <int>[],
      (buffer, chunk) => buffer..addAll(chunk),
    );
    if (command.stdinText != null) {
      process.stdin.write(command.stdinText);
    }
    await process.stdin.close();
    final int exitCode;
    final exitFuture = process.exitCode.timeout(command.timeout);
    if (cancellation != null) {
      exitCode = await Future.any<int>([
        exitFuture,
        cancellation.whenCancelled.then<int>((_) {
          killProcess();
          throw const LocalInstanceCancelledException();
        }),
      ]);
    } else {
      exitCode = await exitFuture;
    }
    cancellation?.throwIfCancelled();
    final stdoutText = decodeProcessOutputBytes(await stdoutFuture);
    final stderrText = decodeProcessOutputBytes(await stderrFuture);
    cancellation?.throwIfCancelled();
    return ProcessResult(process.pid, exitCode, stdoutText, stderrText);
  } on LocalInstanceCancelledException {
    killProcess();
    rethrow;
  } finally {
    cancellation?.removeListener(killProcess);
  }
}
