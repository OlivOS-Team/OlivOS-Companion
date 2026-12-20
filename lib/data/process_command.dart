import 'dart:convert';
import 'dart:io';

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
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String>? environment;
  final String? stdinText;
  final Duration timeout;
}

Future<ProcessResult> runProcessCommand(ProcessCommand command) async {
  final process = await Process.start(
    command.executable,
    command.arguments,
    workingDirectory: command.workingDirectory,
    environment: command.environment,
  );
  final stdoutFuture = process.stdout.transform(utf8.decoder).join();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  if (command.stdinText != null) {
    process.stdin.write(command.stdinText);
  }
  await process.stdin.close();
  final exitCode = await process.exitCode.timeout(command.timeout);
  final stdoutText = await stdoutFuture;
  final stderrText = await stderrFuture;
  return ProcessResult(process.pid, exitCode, stdoutText, stderrText);
}
