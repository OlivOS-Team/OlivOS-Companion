import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/system_file_launcher.dart';
import '../../core/userdata_file_picker.dart';
import '../../data/userdata_file_manager.dart';
import '../../l10n/app_localizations.dart';
import '../../models/local_deployment_progress.dart';
import '../../state/userdata_picker_providers.dart';

class UserdataTransferSnapshot {
  const UserdataTransferSnapshot(this.processedBytes, this.totalBytes);

  final int processedBytes;
  final int? totalBytes;
}

class UserdataTransferProgressDialog extends StatelessWidget {
  const UserdataTransferProgressDialog({
    super.key,
    required this.title,
    required this.fileName,
    required this.progress,
  });

  final String title;
  final String fileName;
  final ValueListenable<UserdataTransferSnapshot?> progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              fileName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder<UserdataTransferSnapshot?>(
              valueListenable: progress,
              builder: (context, value, _) {
                final processed = value?.processedBytes ?? 0;
                final total = value?.totalBytes;
                final fraction = total != null && total > 0
                    ? (processed / total).clamp(0.0, 1.0)
                    : null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LinearProgressIndicator(value: fraction, minHeight: 6),
                    const SizedBox(height: 8),
                    Text(
                      formatProgressBytes(processed, total),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> downloadUserdataTarget({
  required BuildContext context,
  required UserdataFileManager manager,
  required String sourcePath,
  required String suggestedName,
  required bool isDirectory,
  required UserdataSaveTargetPicker pickSaveTarget,
}) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final mimeType = isDirectory
      ? 'application/zip'
      : (mimeTypeForFileName(suggestedName) ?? 'application/octet-stream');
  final extension = p.extension(suggestedName).replaceFirst('.', '');
  UserdataSaveTarget? target;
  try {
    target = await pickSaveTarget(
      suggestedName: suggestedName,
      mimeType: mimeType,
      extensions: isDirectory
          ? const ['zip']
          : (extension.isEmpty ? const [] : [extension]),
      typeLabel: isDirectory ? 'ZIP archive' : 'File',
    );
  } catch (error) {
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.fileManagerPreviewLoadFailed('$error'))),
    );
    return;
  }
  if (target == null || !context.mounted) return;
  final progress = ValueNotifier<UserdataTransferSnapshot?>(
    const UserdataTransferSnapshot(0, null),
  );
  var dialogOpen = true;
  final dialogFuture = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => UserdataTransferProgressDialog(
      title: l10n.fileManagerDownloading,
      fileName: suggestedName,
      progress: progress,
    ),
  );
  unawaited(dialogFuture.whenComplete(() => dialogOpen = false));
  try {
    final savedPath = isDirectory
        ? await manager.zipDirectoryTo(
            sourceDirectory: sourcePath,
            destinationPath: target.path,
            onProgress: (processed, total) =>
                progress.value = UserdataTransferSnapshot(processed, total),
          )
        : await manager.copyFileTo(
            sourcePath: sourcePath,
            destinationPath: target.path,
            onProgress: (processed, total) =>
                progress.value = UserdataTransferSnapshot(processed, total),
          );
    if (dialogOpen && context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      dialogOpen = false;
      await dialogFuture;
    }
    if (target.shareAfter) {
      await const SystemFileLauncher().shareFile(
        path: savedPath,
        mimeType: mimeType,
        title: suggestedName,
      );
    }
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.fileManagerDownloaded(savedPath))),
    );
  } catch (error) {
    if (dialogOpen && context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      dialogOpen = false;
    }
    try {
      await dialogFuture;
    } catch (_) {
      // Ignore dialog dismissal errors.
    }
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.fileManagerPreviewLoadFailed('$error'))),
    );
  } finally {
    progress.dispose();
  }
}
