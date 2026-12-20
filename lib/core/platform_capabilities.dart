import 'dart:io';

/// Set via --dart-define=OLIVOS_REMOTE=true for the Android Remote build.
const bool kOlivOSRemoteBuild = bool.fromEnvironment('OLIVOS_REMOTE');

/// Verified OlivOS source tags bundled with the Android full build.
const androidVerifiedTags = <String>['1.0.8-beta.10'];

/// Whether this build exposes locally deployed OlivOS instances.
bool get localInstancesSupported {
  if (Platform.isIOS) return false;
  if (Platform.isAndroid && kOlivOSRemoteBuild) return false;
  return true;
}

bool get usesAndroidLocalRuntime => Platform.isAndroid && !kOlivOSRemoteBuild;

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
