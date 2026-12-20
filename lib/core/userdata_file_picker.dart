import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class UserdataSaveTarget {
  const UserdataSaveTarget({required this.path, required this.shareAfter});

  final String path;

  /// True when the file was written to an app cache/outbox location and
  /// should be handed to the system share/save sheet.
  final bool shareAfter;
}

Future<String?> pickDataPackageFile() async {
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: 'OlivOS instance data',
        extensions: ['zip'],
        mimeTypes: ['application/zip'],
      ),
    ],
  );
  final path = file?.path;
  if (path == null || path.trim().isEmpty) return null;
  return path;
}

Future<List<XFile>> pickUserdataUploadFiles() {
  return openFiles();
}

Future<UserdataSaveTarget?> pickUserdataSaveTarget({
  required String suggestedName,
  required String mimeType,
  required List<String> extensions,
  required String typeLabel,
}) async {
  if (Platform.isAndroid) {
    final temp = await getTemporaryDirectory();
    final outbox = Directory(p.join(temp.path, 'olivos_outbox'));
    await outbox.create(recursive: true);
    final safeName = suggestedName
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim();
    final name = safeName.isEmpty ? 'olivos-export' : safeName;
    return UserdataSaveTarget(
      path: p.join(outbox.path, name),
      shareAfter: true,
    );
  }
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: [
      XTypeGroup(
        label: typeLabel,
        extensions: extensions,
        mimeTypes: [mimeType],
      ),
    ],
  );
  if (location == null || location.path.trim().isEmpty) return null;
  var path = location.path;
  final extension = extensions.isEmpty ? '' : '.${extensions.first}';
  if (extension.isNotEmpty && p.extension(path).isEmpty) {
    path = '$path$extension';
  }
  return UserdataSaveTarget(path: path, shareAfter: false);
}
