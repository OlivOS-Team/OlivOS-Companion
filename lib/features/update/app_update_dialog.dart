import 'dart:async';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/app_update_installer.dart';
import '../../core/app_update_target.dart';
import '../../core/app_paths.dart';
import '../../data/app_release_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/app_update_settings.dart';
import '../../models/local_deployment_progress.dart';
import '../../state/app_update_provider.dart';
import '../../state/theme_mode_provider.dart';

class AppUpdateDialog extends ConsumerStatefulWidget {
  const AppUpdateDialog({super.key});

  @override
  ConsumerState<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends ConsumerState<AppUpdateDialog> {
  bool _downloading = false;
  int _received = 0;
  int? _total;
  double? _bytesPerSecond;
  String? _downloadedPath;
  String? _actionError;
  String? _infoMessage;
  bool _launching = false;
  final ScrollController _releaseNotesScrollController = ScrollController();

  @override
  void dispose() {
    _releaseNotesScrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final notifier = ref.read(appUpdateProvider.notifier);
      final state = ref.read(appUpdateProvider);
      if (!state.checked && !state.checking) {
        unawaited(notifier.ensureChecked());
      }
    });
  }

  String _errorMessage(Object error) {
    if (error is AppUpdateException) return error.message;
    if (error is AppUpdateInstallException) return error.message;
    return '$error';
  }

  Future<void> _setChannel(AppUpdateChannel channel) async {
    if (_downloading || _launching) return;
    setState(() {
      _downloadedPath = null;
      _actionError = null;
      _infoMessage = null;
    });
    await ref.read(appUpdateProvider.notifier).setChannel(channel);
  }

  Future<void> _download() async {
    if (_downloading) return;
    final state = ref.read(appUpdateProvider);
    final release = state.latestRelease;
    final asset = state.targetAsset;
    if (release == null || asset == null) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _downloading = true;
      _received = 0;
      _total = asset.size;
      _bytesPerSecond = null;
      _downloadedPath = null;
      _actionError = null;
      _infoMessage = null;
    });
    try {
      final network = await ref
          .read(settingsStoreProvider)
          .loadNetworkSettings();
      final dataDirectory = await AppPaths.dataDirectory();
      final destination = p.join(
        dataDirectory.path,
        'updates',
        release.version,
      );
      final result = await ref
          .read(appReleaseRepositoryProvider)
          .downloadAsset(
            release: release,
            asset: asset,
            destinationDirectory: destination,
            network: network,
            onProgress: (received, total, speed) {
              if (!mounted) return;
              setState(() {
                _received = received;
                _total = total;
                _bytesPerSecond = speed;
              });
            },
          );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadedPath = result.path;
        _received = result.size;
        _total = result.size;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _actionError = l10n.appUpdateDownloadFailed(_errorMessage(error));
      });
    }
  }

  Future<void> _openReleaseBrowser() async {
    final l10n = AppLocalizations.of(context);
    final state = ref.read(appUpdateProvider);
    final url =
        state.latestRelease?.htmlUrl.toString() ??
        ref.read(appReleaseRepositoryProvider).releasesPageUrl.toString();
    setState(() {
      _actionError = null;
      _infoMessage = null;
    });
    try {
      await ref.read(appUpdateInstallerProvider).openExternalUrl(url);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _actionError = l10n.appUpdateExternalOpenFailed(_errorMessage(error));
      });
    }
  }

  Future<void> _openReleasesPage() async {
    final url = ref
        .read(appReleaseRepositoryProvider)
        .releasesPageUrl
        .toString();
    await _openExternalUrl(url);
  }

  Future<void> _openExternalUrl(String url) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _actionError = null;
      _infoMessage = null;
    });
    try {
      await ref.read(appUpdateInstallerProvider).openExternalUrl(url);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _actionError = l10n.appUpdateExternalOpenFailed(_errorMessage(error));
      });
    }
  }

  Future<void> _launchInstaller() async {
    final path = _downloadedPath;
    if (path == null || _launching) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _launching = true;
      _actionError = null;
      _infoMessage = null;
    });
    try {
      await ref.read(appUpdateInstallerProvider).launchWindowsInstaller(path);
      if (!mounted) return;
      setState(() {
        _launching = false;
        _infoMessage = l10n.appUpdateInstallerOpened;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _launching = false;
        _actionError = l10n.appUpdateInstallerFailed(_errorMessage(error));
      });
    }
  }

  Future<void> _installApk() async {
    final path = _downloadedPath;
    if (path == null || _launching) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _launching = true;
      _actionError = null;
      _infoMessage = null;
    });
    try {
      await ref.read(appUpdateInstallerProvider).installAndroidApk(path);
      if (!mounted) return;
      setState(() {
        _launching = false;
        _infoMessage = l10n.appUpdateInstallApkOpened;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _launching = false;
        _actionError = l10n.appUpdateInstallFailed(_errorMessage(error));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = ref.watch(appUpdateProvider);
    final target = ref.watch(appUpdateTargetProvider);
    final release = state.latestRelease;
    final busy = state.checking || _downloading || _launching;
    final maxContentHeight = MediaQuery.sizeOf(context).height * 0.72;
    final maxReleaseNotesHeight = (MediaQuery.sizeOf(context).height * 0.30)
        .clamp(160.0, 300.0)
        .toDouble();
    final releaseNotesStyle = MarkdownStyleSheet(
      a: theme.textTheme.bodySmall?.copyWith(
        color: scheme.primary,
        decoration: TextDecoration.underline,
      ),
      p: theme.textTheme.bodySmall,
      pPadding: EdgeInsets.zero,
      code: theme.textTheme.bodySmall?.copyWith(
        fontFamily: 'monospace',
        backgroundColor: scheme.surfaceContainerHighest,
      ),
      h1: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
      h1Padding: EdgeInsets.zero,
      h2: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
      h2Padding: EdgeInsets.zero,
      h3: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.bold),
      h3Padding: EdgeInsets.zero,
      h4: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.bold),
      h4Padding: EdgeInsets.zero,
      h5: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
      h5Padding: EdgeInsets.zero,
      h6: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
      h6Padding: EdgeInsets.zero,
      em: const TextStyle(fontStyle: FontStyle.italic),
      strong: const TextStyle(fontWeight: FontWeight.bold),
      del: const TextStyle(decoration: TextDecoration.lineThrough),
      blockquote: theme.textTheme.bodySmall,
      img: theme.textTheme.bodySmall,
      checkbox: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
      blockSpacing: 6,
      listIndent: 24,
      listBullet: theme.textTheme.bodySmall,
      listBulletPadding: const EdgeInsets.only(right: 4),
      tableHead: theme.textTheme.bodySmall?.copyWith(
        fontWeight: FontWeight.bold,
      ),
      tableBody: theme.textTheme.bodySmall,
      tableHeadAlign: TextAlign.center,
      tablePadding: const EdgeInsets.only(bottom: 4),
      tableBorder: TableBorder.all(color: scheme.outlineVariant),
      tableColumnWidth: const FlexColumnWidth(),
      tableCellsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      tableCellsDecoration: const BoxDecoration(),
      blockquotePadding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 4,
      ),
      blockquoteDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(3),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      codeblockPadding: const EdgeInsets.all(8),
      codeblockDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
    );
    return AlertDialog(
      title: Text(l10n.appUpdateDialogTitle),
      content: SizedBox(
        width: 520,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxContentHeight),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.appUpdateCurrentVersion(state.currentVersion ?? '—'),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                InputDecorator(
                  decoration: InputDecoration(
                    labelText: l10n.appUpdateChannelLabel,
                    contentPadding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<AppUpdateChannel>(
                      key: const Key('app-update-channel-dropdown'),
                      value: state.channel,
                      isExpanded: true,
                      style: theme.textTheme.bodyLarge,
                      items: [
                        DropdownMenuItem(
                          value: AppUpdateChannel.stable,
                          child: Text(l10n.appUpdateChannelStable),
                        ),
                        DropdownMenuItem(
                          value: AppUpdateChannel.beta,
                          child: Text(l10n.appUpdateChannelBeta),
                        ),
                      ],
                      onChanged: busy
                          ? null
                          : (value) {
                              if (value != null) _setChannel(value);
                            },
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.appUpdateLatestVersionLabel,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    Text(
                      release?.version ?? '—',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (state.checking) ...[
                  Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Text(l10n.appUpdateChecking),
                    ],
                  ),
                ] else if (state.error != null) ...[
                  Text(
                    l10n.appUpdateCheckFailed(state.error!),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ] else if (state.checked) ...[
                  if (release == null)
                    Text(
                      l10n.appUpdateNoRelease,
                      style: theme.textTheme.bodyMedium,
                    )
                  else if (!state.hasUpdate)
                    Text(
                      l10n.appUpdateUpToDate,
                      style: theme.textTheme.bodyMedium,
                    )
                  else ...[
                    Text(
                      l10n.appUpdateAvailable(release.version),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ..._buildUpdateActions(
                      context,
                      l10n,
                      theme,
                      scheme,
                      target,
                      state,
                      busy,
                    ),
                  ],
                ],
                if (_infoMessage != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _infoMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ],
                if (_actionError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _actionError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ],
                if (release != null && release.body.trim().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(
                    l10n.appUpdateReleaseNotes,
                    key: const Key('app-update-release-notes-title'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    key: const Key('app-update-release-notes'),
                    constraints: BoxConstraints(
                      maxHeight: maxReleaseNotesHeight,
                    ),
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.5,
                      ),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: Scrollbar(
                      controller: _releaseNotesScrollController,
                      thumbVisibility: true,
                      child: SingleChildScrollView(
                        key: const Key('app-update-release-notes-scroll'),
                        controller: _releaseNotesScrollController,
                        padding: const EdgeInsets.all(10),
                        child: MarkdownBody(
                          data: release.body.trim(),
                          selectable: true,
                          styleSheet: releaseNotesStyle,
                          onTapLink: (text, href, title) {
                            if (href != null && href.isNotEmpty) {
                              unawaited(_openExternalUrl(href));
                            }
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('update-open-releases'),
          onPressed: _openReleasesPage,
          child: Text(l10n.appUpdateOpenReleases),
        ),
        TextButton(
          key: const Key('update-check-again'),
          onPressed: busy
              ? null
              : () => ref.read(appUpdateProvider.notifier).refresh(),
          child: Text(l10n.appUpdateCheckAction),
        ),
        FilledButton(
          key: const Key('update-close'),
          onPressed: _downloading ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }

  List<Widget> _buildUpdateActions(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
    ColorScheme scheme,
    AppUpdateTarget target,
    AppUpdateState state,
    bool busy,
  ) {
    final release = state.latestRelease!;
    switch (target.type) {
      case AppUpdateTargetType.windowsPortable:
        return [
          Text(
            l10n.appUpdateDownloadPortablePrompt(release.version),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('update-download-portable'),
              onPressed: _openReleaseBrowser,
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(l10n.appUpdateDownloadAction),
            ),
          ),
        ];
      case AppUpdateTargetType.windowsInstaller:
      case AppUpdateTargetType.androidFull:
      case AppUpdateTargetType.androidRemote:
        final asset = state.targetAsset;
        if (asset == null) {
          return [
            Text(
              l10n.appUpdateMissingAsset,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ];
        }
        if (_downloading) {
          final fraction = _total != null && _total! > 0
              ? (_received / _total!).clamp(0.0, 1.0)
              : null;
          return [
            Text(l10n.appUpdateDownloading, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: fraction, minHeight: 6),
            const SizedBox(height: 6),
            Text(
              formatProgressTransfer(
                _received,
                _total,
                bytesPerSecond: _bytesPerSecond,
              ),
              style: theme.textTheme.bodySmall,
            ),
          ];
        }
        if (_downloadedPath != null) {
          final isAndroid =
              target.type == AppUpdateTargetType.androidFull ||
              target.type == AppUpdateTargetType.androidRemote;
          return [
            Text(
              l10n.appUpdateInstallerReady,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: Key(
                  isAndroid ? 'update-install-apk' : 'update-open-installer',
                ),
                onPressed: _launching
                    ? null
                    : (isAndroid ? _installApk : _launchInstaller),
                icon: Icon(
                  isAndroid ? Icons.system_update : Icons.install_desktop,
                  size: 18,
                ),
                label: Text(
                  isAndroid
                      ? l10n.appUpdateInstallApk
                      : l10n.appUpdateOpenInstaller,
                ),
              ),
            ),
          ];
        }
        return [
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('update-download-installer'),
              onPressed: busy ? null : _download,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: Text(l10n.appUpdateDownloadAction),
            ),
          ),
        ];
      case AppUpdateTargetType.macos:
      case AppUpdateTargetType.linux:
      case AppUpdateTargetType.ios:
      case AppUpdateTargetType.unsupported:
        return [
          Text(l10n.appUpdateOnlyNotice, style: theme.textTheme.bodyMedium),
        ];
    }
  }
}
