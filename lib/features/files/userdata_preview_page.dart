import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/system_file_launcher.dart';
import '../../data/userdata_file_manager.dart';
import '../../l10n/app_localizations.dart';
import '../../models/local_deployment_progress.dart';
import '../../state/userdata_picker_providers.dart';
import 'userdata_transfer_dialogs.dart';

final systemFileLauncherProvider = Provider<SystemFileLauncher>(
  (ref) => const SystemFileLauncher(),
);

class UserdataPreviewPage extends ConsumerStatefulWidget {
  const UserdataPreviewPage({
    super.key,
    required this.manager,
    required this.path,
  });

  final UserdataFileManager manager;
  final String path;

  @override
  ConsumerState<UserdataPreviewPage> createState() =>
      _UserdataPreviewPageState();
}

class _UserdataPreviewPageState extends ConsumerState<UserdataPreviewPage> {
  UserdataPreviewInfo? _info;
  UserdataTextPreview? _text;
  Object? _error;
  bool _loading = true;
  int _imageVersion = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final info = await widget.manager.previewInfo(widget.path);
      _info = info;
      if (info.kind == UserdataFileKind.text) {
        final text = await widget.manager.readTextPreview(info.path);
        _text = text;
      }
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  Future<void> _refreshImage() async {
    PaintingBinding.instance.imageCache.clear();
    try {
      await FileImage(File(widget.path)).evict();
    } catch (_) {
      // The file may have been deleted; _load reports the failure.
    }
    if (mounted) setState(() => _imageVersion++);
    await _load();
  }

  Future<void> _copyText() async {
    final text = _text;
    if (text == null) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: text.content));
    messenger.showSnackBar(SnackBar(content: Text(l10n.fileManagerCopied)));
  }

  Future<void> _openExternal() async {
    final info = _info;
    if (info == null) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(systemFileLauncherProvider)
          .openFile(path: info.path, mimeType: info.mimeType);
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.fileManagerOpenExternalFailed('$error'))),
      );
    }
  }

  Future<void> _download() async {
    final info = _info;
    if (info == null) return;
    await downloadUserdataTarget(
      context: context,
      manager: widget.manager,
      sourcePath: info.path,
      suggestedName: info.name,
      isDirectory: false,
      pickSaveTarget: ref.read(userdataSaveTargetPickerProvider),
    );
  }

  String _kindLabel(AppLocalizations l10n, UserdataFileKind kind) {
    return switch (kind) {
      UserdataFileKind.image => l10n.fileManagerKindImage,
      UserdataFileKind.text => l10n.fileManagerKindText,
      UserdataFileKind.audio => l10n.fileManagerKindAudio,
      UserdataFileKind.video => l10n.fileManagerKindVideo,
      UserdataFileKind.other => l10n.fileManagerKindOther,
    };
  }

  String _formatDate(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    final local = value.toLocal();
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final info = _info;
    final title = info?.name ?? p.basename(widget.path);
    return Scaffold(
      appBar: AppBar(
        title: Text(title, overflow: TextOverflow.ellipsis),
        actions: [
          if (info != null &&
              info.kind == UserdataFileKind.text &&
              _text != null)
            IconButton(
              key: const Key('preview-copy-text'),
              tooltip: l10n.fileManagerCopy,
              icon: const Icon(Icons.copy_outlined),
              onPressed: _copyText,
            ),
          IconButton(
            key: const Key('preview-refresh'),
            tooltip: l10n.fileManagerRefresh,
            icon: const Icon(Icons.refresh),
            onPressed: _loading
                ? null
                : (info?.kind == UserdataFileKind.image
                      ? _refreshImage
                      : _load),
          ),
          if (info != null)
            IconButton(
              key: const Key('preview-download'),
              tooltip: l10n.fileManagerDownload,
              icon: const Icon(Icons.download_outlined),
              onPressed: _download,
            ),
        ],
      ),
      body: _buildBody(context, l10n, theme, info),
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
    UserdataPreviewInfo? info,
  ) {
    if (info == null && _loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(l10n.fileManagerPreviewLoading),
          ],
        ),
      );
    }
    if (info == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 40,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                l10n.fileManagerPreviewLoadFailed('$_error'),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              Text(
                '${l10n.fileManagerFileSize}: '
                '${formatProgressBytes(info.size, null)}',
                style: theme.textTheme.bodySmall,
              ),
              Text(
                '${l10n.fileManagerModified}: ${_formatDate(info.modifiedAt)}',
                style: theme.textTheme.bodySmall,
              ),
              Text(
                '${l10n.fileManagerFileType}: ${_kindLabel(l10n, info.kind)}',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        if (_loading) const LinearProgressIndicator(),
        Expanded(child: _buildContent(l10n, theme, info)),
      ],
    );
  }

  Widget _buildContent(
    AppLocalizations l10n,
    ThemeData theme,
    UserdataPreviewInfo info,
  ) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 40,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                l10n.fileManagerPreviewLoadFailed('$_error'),
                textAlign: TextAlign.center,
              ),
              if (info.kind == UserdataFileKind.text) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _download,
                  icon: const Icon(Icons.download_outlined),
                  label: Text(l10n.fileManagerDownload),
                ),
              ],
            ],
          ),
        ),
      );
    }
    switch (info.kind) {
      case UserdataFileKind.image:
        final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
        final logicalWidth = MediaQuery.sizeOf(context).width;
        final targetWidth = math
            .min(2048, (logicalWidth * devicePixelRatio).round())
            .clamp(64, 4096);
        final isGif = info.name.toLowerCase().endsWith('.gif');
        return InteractiveViewer(
          minScale: 0.5,
          maxScale: 6,
          child: Center(
            child: Image.file(
              File(info.path),
              key: ValueKey('userdata-image-$_imageVersion'),
              fit: BoxFit.contain,
              cacheWidth: isGif ? null : targetWidth,
              errorBuilder: (context, error, stackTrace) => Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n.fileManagerImageLoadFailed,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        );
      case UserdataFileKind.text:
        final text = _text;
        if (text == null) {
          return Center(child: Text(l10n.fileManagerPreviewLoading));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (text.truncated)
              Container(
                color: theme.colorScheme.secondaryContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  l10n.fileManagerTextTruncated(
                    formatProgressBytes(text.totalBytes, null),
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: SelectableText(
                  text.content,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ),
            ),
          ],
        );
      case UserdataFileKind.audio:
      case UserdataFileKind.video:
        final isAudio = info.kind == UserdataFileKind.audio;
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isAudio ? Icons.audiotrack_outlined : Icons.movie_outlined,
                  size: 56,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 16),
                Text(
                  isAudio
                      ? l10n.fileManagerKindAudio
                      : l10n.fileManagerKindVideo,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.fileManagerMediaHint,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  key: const Key('preview-open-external'),
                  onPressed: _openExternal,
                  icon: const Icon(Icons.open_in_new),
                  label: Text(l10n.fileManagerOpenWithSystem),
                ),
              ],
            ),
          ),
        );
      case UserdataFileKind.other:
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.insert_drive_file_outlined,
                  size: 56,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 16),
                Text(
                  l10n.fileManagerUnsupportedPreview,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _download,
                  icon: const Icon(Icons.download_outlined),
                  label: Text(l10n.fileManagerDownload),
                ),
              ],
            ),
          ),
        );
    }
  }
}
