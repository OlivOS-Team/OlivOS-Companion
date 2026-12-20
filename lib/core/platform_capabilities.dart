import 'dart:io';

/// Set via --dart-define=OLIVOS_LITE=true for the Android Lite build.
const bool kOlivOSLiteBuild = bool.fromEnvironment('OLIVOS_LITE');

/// Verified OlivOS source tags bundled with the Android full build.
const androidVerifiedTags = <String>['1.0.8-beta.10'];

/// Whether this build exposes locally deployed OlivOS instances.
bool get localInstancesSupported {
  if (Platform.isIOS) return false;
  if (Platform.isAndroid && kOlivOSLiteBuild) return false;
  return true;
}

bool get usesAndroidLocalRuntime => Platform.isAndroid && !kOlivOSLiteBuild;

bool get androidLiteBlocked =>
    Platform.isAndroid && (kOlivOSLiteBuild || !localInstancesSupported);
