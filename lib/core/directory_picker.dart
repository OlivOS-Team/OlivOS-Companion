import 'dart:io';

import 'package:file_selector/file_selector.dart';

typedef DirectoryPicker = Future<String?> Function({String? initialDirectory});

/// Opens the platform directory picker and returns the selected path.
///
/// Returns null when the user cancels. On Android the picker uses a document
/// tree URI and does not accept a filesystem path as its initial location, so
/// it starts at the last location chosen there.
Future<String?> pickDirectory({String? initialDirectory}) async {
  final initial = Platform.isAndroid
      ? null
      : await _nearestExistingDirectory(initialDirectory);
  return getDirectoryPath(initialDirectory: initial);
}

Future<String?> _nearestExistingDirectory(String? path) async {
  final trimmed = path?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  var current = Directory(trimmed);
  for (var depth = 0; depth < 64; depth++) {
    try {
      if (await current.exists()) return current.path;
    } catch (_) {
      return null;
    }
    final parent = current.parent;
    if (parent.path == current.path) break;
    current = parent;
  }
  return null;
}
