import 'dart:io';

/// Set via --dart-define=OLIVOS_REMOTE=true for the Android Remote build.
const bool kOlivOSRemoteBuild = bool.fromEnvironment('OLIVOS_REMOTE');

/// Whether this build exposes locally deployed OlivOS instances.
bool get localInstancesSupported {
  if (Platform.isIOS) return false;
  if (Platform.isAndroid && kOlivOSRemoteBuild) return false;
  return true;
}

bool get usesAndroidLocalRuntime => Platform.isAndroid && !kOlivOSRemoteBuild;

/// Android full builds keep local instance directories fixed under the
/// platform-managed root; custom directory selection is not offered there.
bool localDirectoryCustomizationSupported({bool? androidRuntime}) {
  final android = androidRuntime ?? usesAndroidLocalRuntime;
  return !android;
}

/// Whether the built-in file manager can hand folders to the OS file manager.
bool get systemFileManagerSupported =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// Desktop platforms can run official GitHub Release CLI builds.
bool get localReleaseAssetsSupported =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

bool get androidRemoteBlocked =>
    Platform.isAndroid && (kOlivOSRemoteBuild || !localInstancesSupported);

/// Whether package management is available for a local instance.
///
/// Android full builds use a fixed built-in Python environment and release
/// instances bundle their own Python, so neither supports package management.
bool localPackageManagementAvailable({
  required bool isRelease,
  bool? androidRuntime,
}) {
  final android = androidRuntime ?? usesAndroidLocalRuntime;
  return !android && !isRelease;
}
