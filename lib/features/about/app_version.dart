import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:yaml/yaml.dart';

/// The application version declared in pubspec.yaml.
class AppVersion {
  const AppVersion({required this.version, required this.buildNumber});

  final String version;
  final String buildNumber;

  String get fullVersion =>
      buildNumber.isEmpty ? version : '$version+$buildNumber';

  static AppVersion parse(String pubspec) {
    final document = loadYaml(pubspec);
    if (document is! YamlMap) {
      throw const FormatException('pubspec.yaml is not a YAML map');
    }
    final rawValue = document['version'];
    if (rawValue is! String || rawValue.trim().isEmpty) {
      throw const FormatException('pubspec.yaml has no version');
    }

    final value = rawValue.trim();
    final separator = value.indexOf('+');
    final version = separator == -1 ? value : value.substring(0, separator);
    final buildNumber = separator == -1 ? '' : value.substring(separator + 1);
    if (version.isEmpty) {
      throw const FormatException('pubspec.yaml has an invalid version');
    }
    return AppVersion(version: version, buildNumber: buildNumber);
  }
}

/// Reads the real build number from the bundled pubspec instead of Android's
/// versionCode, which includes a per-ABI offset in split APKs.
Future<AppVersion> loadAppVersion() async {
  try {
    return AppVersion.parse(await rootBundle.loadString('pubspec.yaml'));
  } on Object {
    // Keep the version visible if the asset is unavailable in an unusual build.
    final info = await PackageInfo.fromPlatform();
    return AppVersion(
      version: info.version,
      buildNumber: info.buildNumber.trim(),
    );
  }
}
