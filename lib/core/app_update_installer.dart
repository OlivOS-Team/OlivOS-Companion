import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

import 'system_file_launcher.dart';

class AppUpdateInstallException implements Exception {
  const AppUpdateInstallException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Platform actions used after an update package has been downloaded.
class AppUpdateInstaller {
  const AppUpdateInstaller();

  Future<void> openExternalUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme.isEmpty) {
      throw const AppUpdateInstallException('链接无效');
    }
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened) {
      throw const AppUpdateInstallException('无法打开外部浏览器');
    }
  }

  Future<void> launchWindowsInstaller(String path) async {
    if (!Platform.isWindows) {
      throw const AppUpdateInstallException('仅 Windows 支持打开安装向导');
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
    if (!opened) {
      throw const AppUpdateInstallException('无法打开安装向导');
    }
  }

  Future<void> installAndroidApk(String path) async {
    if (!Platform.isAndroid) {
      throw const AppUpdateInstallException('仅 Android 支持安装 APK');
    }
    await const SystemFileLauncher().installAndroidPackage(path: path);
  }
}
