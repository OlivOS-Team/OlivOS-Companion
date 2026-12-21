import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/local_instance_paths.dart';
import '../../data/local_operation_cancellation.dart';
import '../../data/local_runtime.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../models/local_deployment_progress.dart';
import '../../state/local_instances_provider.dart';
import '../../widgets/local_deployment_progress_view.dart';

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  return '${(mb / 1024).toStringAsFixed(2)} GB';
}

class LocalPackageDialog extends ConsumerStatefulWidget {
  const LocalPackageDialog({super.key, required this.profile});

  final InstanceProfile profile;

  @override
  ConsumerState<LocalPackageDialog> createState() => _LocalPackageDialogState();
}

class _LocalPackageDialogState extends ConsumerState<LocalPackageDialog> {
  final _installController = TextEditingController();
  List<LocalPackageInfo>? _packages;
  int _venvSize = 0;
  bool _loading = true;
  bool _busy = false;
  bool _cancelling = false;
  LocalDeploymentProgress? _deploymentProgress;
  LocalOperationCancellation? _cancellation;
  String? _error;
  String? _status;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _installController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = ref.read(localInstanceServiceProvider);
      final packages = await service.listPackages(widget.profile);
      final size = await service.venvSizeBytes(widget.profile);
      if (!mounted) return;
      setState(() {
        _packages = packages;
        _venvSize = size;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _loading = false;
        _error = l10n.localPackagesLoadFailed('$error');
      });
    }
  }

  Future<void> _runAction(
    Future<void> Function() action, {
    String? successMessage,
  }) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _cancelling = false;
      _deploymentProgress = null;
      _cancellation = null;
      _error = null;
      _status = null;
    });
    try {
      await action();
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = successMessage ?? l10n.localPackageActionDone;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.localPackageActionFailed('$error');
      });
    }
  }

  Future<void> _install() async {
    final spec = _installController.text.trim();
    if (spec.isEmpty) return;
    await _runAction(() async {
      await ref
          .read(localInstanceServiceProvider)
          .installPackage(widget.profile, spec);
      _installController.clear();
    });
  }

  Future<void> _exportRequirements() async {
    final l10n = AppLocalizations.of(context);
    try {
      final text = await ref
          .read(localInstanceServiceProvider)
          .exportRequirements(widget.profile);
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      setState(() => _status = l10n.localRequirementsCopied);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = l10n.localPackageActionFailed('$error'));
    }
  }

  Future<void> _rebuild() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.localRebuildEnv),
        content: Text(l10n.localRebuildEnvConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.localRebuildEnv),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final cancellation = LocalOperationCancellation();
    setState(() {
      _busy = true;
      _cancelling = false;
      _cancellation = cancellation;
      _deploymentProgress = null;
      _error = null;
      _status = null;
    });
    try {
      await ref
          .read(localInstanceStatesProvider.notifier)
          .rebuildEnvironment(
            profile: widget.profile,
            cancellation: cancellation,
            onProgress: (progress) {
              if (mounted) setState(() => _deploymentProgress = progress);
            },
          );
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _cancelling = false;
        _cancellation = null;
        _deploymentProgress = null;
        _status = l10n.localRebuildEnvDone;
      });
    } on LocalInstanceCancelledException {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _cancelling = false;
        _cancellation = null;
        _deploymentProgress = null;
        _error = null;
        _status = l10n.localDeployCancelled;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _cancelling = false;
        _cancellation = null;
        _deploymentProgress = null;
        _error = l10n.localPackageActionFailed('$error');
      });
    }
  }

  void _cancelRebuild() {
    if (_cancelling) return;
    _cancellation?.cancel();
    setState(() => _cancelling = true);
  }

  Future<void> _uninstall(LocalPackageInfo package) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.localUninstallAction),
        content: Text(l10n.localUninstallConfirm(package.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.localUninstallAction),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runAction(() async {
      await ref
          .read(localInstanceServiceProvider)
          .uninstallPackage(widget.profile, package.name);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final paths = widget.profile.local == null
        ? null
        : LocalInstancePaths(widget.profile.local!);
    return AlertDialog(
      title: Text(l10n.localPackageManagerTitle(widget.profile.name)),
      content: SizedBox(
        width: 560,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.localPythonExecutable(
                paths?.pythonExecutable(isWindows: Platform.isWindows) ?? '',
              ),
              style: theme.textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.localVenvSize(_formatBytes(_venvSize)),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _installController,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: l10n.localInstallPackageLabel,
                    ),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _busy ? null : _install(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : _install,
                  child: Text(l10n.localInstallAction),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _load,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: Text(l10n.localRefresh),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _exportRequirements,
                  icon: const Icon(Icons.file_download_outlined, size: 16),
                  label: Text(l10n.localExportRequirements),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _rebuild,
                  icon: const Icon(Icons.build_outlined, size: 16),
                  label: Text(l10n.localRebuildEnv),
                ),
              ],
            ),
            if (_deploymentProgress != null || _cancellation != null) ...[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 190),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_cancelling)
                        const LocalDeploymentCancellingIndicator(),
                      if (_deploymentProgress != null)
                        LocalDeploymentProgressView(
                          progress: _deploymentProgress,
                        ),
                      if (_cancellation != null)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            key: const Key('local-package-rebuild-cancel'),
                            onPressed: _cancelling ? null : _cancelRebuild,
                            child: _cancelling
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(l10n.localDeployCancelling),
                                    ],
                                  )
                                : Text(l10n.cancel),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            if (_status != null)
              Text(
                _status!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            if (_error != null)
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            const Divider(height: 16),
            Expanded(
              child: _loading
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 8),
                          Text(l10n.localPackagesLoading),
                        ],
                      ),
                    )
                  : _packages == null || _packages!.isEmpty
                  ? Center(child: Text(l10n.localLogsEmpty))
                  : ListView.builder(
                      itemCount: _packages!.length,
                      itemBuilder: (context, index) {
                        final package = _packages![index];
                        return ListTile(
                          dense: true,
                          title: Text(package.name),
                          subtitle: Text(package.version),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: l10n.localUpgradeAction,
                                icon: const Icon(
                                  Icons.arrow_circle_up_outlined,
                                  size: 18,
                                ),
                                onPressed: _busy
                                    ? null
                                    : () => _runAction(() async {
                                        await ref
                                            .read(localInstanceServiceProvider)
                                            .upgradePackage(
                                              widget.profile,
                                              package.name,
                                            );
                                      }),
                              ),
                              IconButton(
                                tooltip: l10n.localUninstallAction,
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                ),
                                onPressed: _busy
                                    ? null
                                    : () => _uninstall(package),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}

class LocalLogsDialog extends ConsumerStatefulWidget {
  const LocalLogsDialog({super.key, required this.profile});

  final InstanceProfile profile;

  @override
  ConsumerState<LocalLogsDialog> createState() => _LocalLogsDialogState();
}

class _LocalLogsDialogState extends ConsumerState<LocalLogsDialog> {
  List<String>? _lines;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final config = widget.profile.local;
    if (config == null) {
      setState(() => _lines = const []);
      return;
    }
    final file = File(LocalInstancePaths(config).logFilePath);
    try {
      if (!await file.exists()) {
        if (mounted) setState(() => _lines = const []);
        return;
      }
      final text = await file.readAsString();
      final lines = text.split('\n').where((line) => line.isNotEmpty).toList();
      if (mounted) {
        setState(() {
          _lines = lines.length > 400
              ? lines.sublist(lines.length - 400)
              : lines;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l10n.localLogsTitle(widget.profile.name)),
      content: SizedBox(
        width: 640,
        height: 420,
        child: _error != null
            ? Text(_error!)
            : _lines == null
            ? const Center(child: CircularProgressIndicator())
            : _lines!.isEmpty
            ? Center(child: Text(l10n.localLogsEmpty))
            : SingleChildScrollView(
                reverse: true,
                child: SelectableText(
                  const LineSplitter().convert(_lines!.join('\n')).join('\n'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ),
      ),
      actions: [
        TextButton(onPressed: _load, child: Text(l10n.localRefresh)),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
