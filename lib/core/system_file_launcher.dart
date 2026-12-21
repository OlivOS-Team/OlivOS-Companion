import 'dart:io';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

class SystemFileException implements Exception {
  const SystemFileException(this.message);

  final String message;

  @override
  String toString() => 'SystemFileException: $message';
}

String? mimeTypeForFileName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return null;
  final ext = name.substring(dot + 1).toLowerCase();
  return switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'bmp' => 'image/bmp',
    'txt' || 'log' || 'ini' || 'cfg' || 'conf' || 'properties' => 'text/plain',
    'json' => 'application/json',
    'yaml' || 'yml' => 'application/yaml',
    'toml' => 'application/toml',
    'xml' => 'application/xml',
    'html' || 'htm' => 'text/html',
    'css' => 'text/css',
    'js' || 'mjs' => 'text/javascript',
    'ts' => 'text/typescript',
    'py' => 'text/x-python',
    'dart' => 'text/x-dart',
    'md' => 'text/markdown',
    'csv' => 'text/csv',
    'mp3' => 'audio/mpeg',
    'wav' => 'audio/wav',
    'flac' => 'audio/flac',
    'm4a' => 'audio/mp4',
    'aac' => 'audio/aac',
    'ogg' => 'audio/ogg',
    'opus' => 'audio/opus',
    'mp4' => 'video/mp4',
    'webm' => 'video/webm',
    'mkv' => 'video/x-matroska',
    'mov' => 'video/quicktime',
    'avi' => 'video/x-msvideo',
    'm4v' => 'video/x-m4v',
    'zip' => 'application/zip',
    'pdf' => 'application/pdf',
    _ => null,
  };
}

/// Opens or shares local files using the platform's default applications.
class SystemFileLauncher {
  const SystemFileLauncher();

  static const _channel = MethodChannel('olivos_companion/system_files');

  Future<void> openFile({
    required String path,
    required String mimeType,
  }) async {
    if (Platform.isAndroid) {
      final result = await _invokeAndroid('openFile', <String, Object?>{
        'path': path,
        'mimeType': mimeType,
      });
      if (result == false) {
        throw const SystemFileException('没有可打开该文件的应用');
      }
      return;
    }
    final uri = Uri.file(path);
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (opened) return;
    try {
      if (Platform.isWindows) {
        await Process.start(
          'powershell.exe',
          const [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'Start-Process -LiteralPath $env:OLIVOS_OPEN_PATH',
          ],
          environment: <String, String>{
            ...Platform.environment,
            'OLIVOS_OPEN_PATH': path,
          },
          mode: ProcessStartMode.detached,
        );
      } else if (Platform.isMacOS) {
        await Process.start('open', <String>[path]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[path]);
      } else {
        throw const SystemFileException('当前平台不支持打开本地文件');
      }
    } catch (error) {
      throw SystemFileException('无法打开文件：$error');
    }
  }

  Future<void> openDirectory({required String path}) async {
    if (!Directory(path).existsSync()) {
      throw SystemFileException('目录不存在：$path');
    }
    if (Platform.isAndroid) {
      throw const SystemFileException('当前平台不支持在系统文件管理器中打开目录');
    }
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.file(path),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (opened) return;
    try {
      if (Platform.isWindows) {
        await Process.start(
          'powershell.exe',
          const [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'Start-Process -LiteralPath $env:OLIVOS_OPEN_PATH',
          ],
          environment: <String, String>{
            ...Platform.environment,
            'OLIVOS_OPEN_PATH': path,
          },
          mode: ProcessStartMode.detached,
        );
      } else if (Platform.isMacOS) {
        await Process.start('open', <String>[path]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[path]);
      } else {
        throw const SystemFileException('当前平台不支持在系统文件管理器中打开目录');
      }
    } catch (error) {
      if (error is SystemFileException) rethrow;
      throw SystemFileException('无法打开目录：$error');
    }
  }

  Future<void> installAndroidPackage({required String path}) async {
    if (!Platform.isAndroid) {
      throw const SystemFileException('当前平台不支持安装 APK');
    }
    final result = await _invokeAndroid('installApk', <String, Object?>{
      'path': path,
      'mimeType': 'application/vnd.android.package-archive',
    });
    if (result == false) {
      throw const SystemFileException('无法启动系统安装器');
    }
  }

  Future<void> shareFile({
    required String path,
    required String mimeType,
    String? title,
  }) async {
    if (Platform.isAndroid) {
      await _invokeAndroid('shareFile', <String, Object?>{
        'path': path,
        'mimeType': mimeType,
        if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      });
      return;
    }
    await openFile(path: path, mimeType: mimeType);
  }

  Future<Object?> _invokeAndroid(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (error) {
      throw SystemFileException(error.message ?? '无法调用系统文件操作');
    } on MissingPluginException {
      throw const SystemFileException('当前平台不支持系统文件操作');
    }
  }
}
