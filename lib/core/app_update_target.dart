import 'dart:ffi' show Abi;
import 'dart:io';

import 'app_paths.dart';
import 'platform_capabilities.dart';

enum AppUpdateTargetType {
  windowsPortable,
  windowsInstaller,
  macos,
  linux,
  androidFull,
  androidRemote,
  ios,
  unsupported,
}

class AppUpdateTarget {
  const AppUpdateTarget({required this.type, required this.abi});

  final AppUpdateTargetType type;
  final Abi abi;

  /// Whether the update page can download and install an asset in-app.
  bool get supportsInAppInstall =>
      type == AppUpdateTargetType.windowsInstaller ||
      type == AppUpdateTargetType.androidFull ||
      type == AppUpdateTargetType.androidRemote;
}

AppUpdateTarget detectAppUpdateTarget() {
  return resolveAppUpdateTarget(
    isWindows: Platform.isWindows,
    isMacOS: Platform.isMacOS,
    isLinux: Platform.isLinux,
    isAndroid: Platform.isAndroid,
    isIOS: Platform.isIOS,
    isPortable: AppPaths.isPortable,
    isRemoteBuild: kOlivOSRemoteBuild,
    abi: Abi.current(),
  );
}

AppUpdateTarget resolveAppUpdateTarget({
  required bool isWindows,
  required bool isMacOS,
  required bool isLinux,
  required bool isAndroid,
  required bool isIOS,
  required bool isPortable,
  required bool isRemoteBuild,
  required Abi abi,
}) {
  if (isWindows) {
    return AppUpdateTarget(
      type: isPortable
          ? AppUpdateTargetType.windowsPortable
          : AppUpdateTargetType.windowsInstaller,
      abi: abi,
    );
  }
  if (isAndroid) {
    return AppUpdateTarget(
      type: isRemoteBuild
          ? AppUpdateTargetType.androidRemote
          : AppUpdateTargetType.androidFull,
      abi: abi,
    );
  }
  if (isIOS) {
    return AppUpdateTarget(type: AppUpdateTargetType.ios, abi: abi);
  }
  if (isMacOS) {
    return AppUpdateTarget(type: AppUpdateTargetType.macos, abi: abi);
  }
  if (isLinux) {
    return AppUpdateTarget(type: AppUpdateTargetType.linux, abi: abi);
  }
  return AppUpdateTarget(type: AppUpdateTargetType.unsupported, abi: abi);
}
