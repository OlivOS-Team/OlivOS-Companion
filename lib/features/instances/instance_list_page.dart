import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:material_ui/material_ui.dart';

import '../../core/local_instance_paths.dart';
import '../../core/platform_capabilities.dart';
import '../../core/source_channel.dart';
import '../../core/system_file_launcher.dart';
import '../../core/url_utils.dart';
import '../../core/userdata_file_picker.dart';
import '../../core/webui_language.dart';
import '../../data/config_transfer.dart';
import '../../data/keep_alive_service.dart';
import '../../data/local_data_archive.dart';
import '../../data/local_instance_runtime.dart';
import '../../data/local_instance_service.dart';
import '../../data/local_operation_cancellation.dart';
import '../../data/local_webui_config.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_error_localizations.dart';
import '../../l10n/app_localizations.dart';
import '../../models/app_language.dart';
import '../../models/instance_profile.dart';
import '../../models/keep_alive_state.dart';
import '../../models/local_deployment_progress.dart';
import '../../models/local_storage_settings.dart';
import '../../state/app_update_provider.dart';
import '../../state/general_settings_provider.dart';
import '../../state/instances_provider.dart';
import '../../state/language_mode_provider.dart';
import '../../state/local_instances_provider.dart';
import '../../state/local_webui_config_provider.dart';
import '../../state/theme_mode_provider.dart';
import '../../widgets/app_menu.dart';
import '../about/about_dialog.dart';
import '../about/app_version.dart';
import '../files/userdata_file_manager_page.dart';
import '../local/android_local_instance_switch.dart';
import '../local/local_change_port_dialog.dart';
import '../local/local_deployment_progress_dialog.dart';
import '../local/local_dialogs.dart';
import '../local/local_import_dialog.dart';
import '../local/local_package_dialog.dart';
import '../local/local_reset_credentials_dialog.dart';
import '../local/local_settings_dialog.dart';
import '../local/local_source_update_dialog.dart';
import '../local/local_version_support.dart';
import '../qr/qr_code_dialog.dart';
import '../qr/qr_image_decoder.dart';
import '../qr/qr_scanner_page.dart';
import '../settings/download_settings_dialog.dart';
import '../settings/general_settings_dialog.dart';
import '../settings/keep_alive_dialog.dart';
import '../update/app_update_dialog.dart';
import '../webview/instance_webview_page.dart';

bool get _supportsQrScanning =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

enum _TagTone { primary, danger, warning }

_TagTone _localStatusTone(LocalInstanceStateStatus? status) {
  return switch (status) {
    LocalInstanceStateStatus.running => _TagTone.primary,
    LocalInstanceStateStatus.waiting ||
    LocalInstanceStateStatus.preparing ||
    LocalInstanceStateStatus.starting ||
    LocalInstanceStateStatus.stopping => _TagTone.warning,
    LocalInstanceStateStatus.stopped ||
    LocalInstanceStateStatus.error ||
    null => _TagTone.danger,
  };
}

String _localStatusLabel(
  AppLocalizations l10n,
  LocalInstanceStateStatus? status,
) {
  return switch (status) {
    LocalInstanceStateStatus.waiting => l10n.localStatusWaiting,
    LocalInstanceStateStatus.preparing => l10n.localStatusPreparing,
    LocalInstanceStateStatus.starting => l10n.localStatusStarting,
    LocalInstanceStateStatus.running => l10n.localStatusRunning,
    LocalInstanceStateStatus.stopping => l10n.localStatusStopping,
    LocalInstanceStateStatus.error => l10n.localStatusError,
    _ => l10n.localStatusStopped,
  };
}

class InstanceListPage extends ConsumerStatefulWidget {
  const InstanceListPage({super.key});

  @override
  ConsumerState<InstanceListPage> createState() => _InstanceListPageState();
}

class _InstanceListPageState extends ConsumerState<InstanceListPage> {
  bool _batchMode = false;
  final Set<String> _selectedIds = {};
  Timer? _keepAliveTimer;
  bool _keepAlivePrompted = false;
  bool _keepAliveDialogOpen = false;
  bool _pendingKeepAliveOpen = false;
  ValueNotifier<bool>? _launchCompleted;
  KeepAliveService? _keepAliveService;

  @override
  void initState() {
    super.initState();
    if (ref.read(keepAliveSupportedProvider)) {
      final service = ref.read(keepAliveServiceProvider);
      _keepAliveService = service;
      service.setOpenHandler(_handleKeepAliveOpenRequest);
    }
    final launchCompleted = ref.read(launchAnimationCompletedProvider);
    _launchCompleted = launchCompleted;
    launchCompleted.addListener(_handleLaunchAnimationChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _maybeCheckLocalUpdates();
      if (_launchCompleted?.value ?? false) {
        unawaited(_handleKeepAliveLaunchWake());
      }
    });
  }

  @override
  void dispose() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _launchCompleted?.removeListener(_handleLaunchAnimationChanged);
    _keepAliveService?.setOpenHandler(null);
    _keepAliveService = null;
    super.dispose();
  }

  void _handleLaunchAnimationChanged() {
    if (_launchCompleted?.value ?? false) {
      unawaited(_handleKeepAliveLaunchWake());
    }
  }

  Future<void> _handleKeepAliveLaunchWake() async {
    if (!mounted || !ref.read(keepAliveSupportedProvider)) return;
    if (_pendingKeepAliveOpen) {
      _pendingKeepAliveOpen = false;
      _keepAlivePrompted = true;
      await _openKeepAliveDialog(context, guidedPrompt: false);
      return;
    }
    bool pending = false;
    try {
      pending = await ref
          .read(keepAliveServiceProvider)
          .takePendingOpenKeepAlive();
    } catch (_) {
      pending = false;
    }
    if (!mounted) return;
    if (pending) {
      _keepAlivePrompted = true;
      await _openKeepAliveDialog(context, guidedPrompt: false);
      return;
    }
    _scheduleKeepAliveAutoPrompt();
  }

  void _handleKeepAliveOpenRequest() {
    if (!mounted || !ref.read(keepAliveSupportedProvider)) return;
    if (!(_launchCompleted?.value ?? false)) {
      _pendingKeepAliveOpen = true;
      return;
    }
    if (_keepAliveDialogOpen) return;
    _keepAlivePrompted = true;
    unawaited(_openKeepAliveDialog(context, guidedPrompt: false));
  }

  void _scheduleKeepAliveAutoPrompt() {
    if (!mounted || !ref.read(keepAliveSupportedProvider)) return;
    if (_keepAlivePrompted || _keepAliveDialogOpen) return;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer(ref.read(keepAlivePromptDelayProvider), () {
      _keepAliveTimer = null;
      unawaited(_maybeShowKeepAlivePrompt());
    });
  }

  Future<void> _maybeShowKeepAlivePrompt() async {
    if (!mounted || !ref.read(keepAliveSupportedProvider)) return;
    if (_keepAlivePrompted || _keepAliveDialogOpen) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    final List<InstanceProfile> profiles;
    try {
      profiles = await ref.read(instancesProvider.future);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (!profiles.any((profile) => profile.isLocal)) return;
    bool dontAsk;
    try {
      final settings = await ref
          .read(settingsStoreProvider)
          .loadKeepAliveSettings();
      dontAsk = settings.dontAsk;
    } catch (_) {
      return;
    }
    if (!mounted || dontAsk) return;
    final KeepAliveState state;
    try {
      state = await ref.read(keepAliveServiceProvider).getState();
    } catch (_) {
      return;
    }
    if (!mounted || _keepAlivePrompted || _keepAliveDialogOpen) return;
    final currentRoute = ModalRoute.of(context);
    if (currentRoute != null && !currentRoute.isCurrent) return;
    if (!state.needsPrompt) return;
    _keepAlivePrompted = true;
    await _openKeepAliveDialog(context, guidedPrompt: true);
  }

  Future<void> _openKeepAliveDialog(
    BuildContext context, {
    required bool guidedPrompt,
  }) async {
    if (_keepAliveDialogOpen) return;
    _keepAliveDialogOpen = true;
    try {
      await showDialog<void>(
        context: context,
        useRootNavigator: true,
        builder: (_) => KeepAliveDialog(guidedPrompt: guidedPrompt),
      );
    } finally {
      _keepAliveDialogOpen = false;
    }
  }

  Future<void> _maybeCheckLocalUpdates() async {
    if (!localInstancesSupported || usesAndroidLocalRuntime) return;
    try {
      final profiles = await ref.read(instancesProvider.future);
      final locals = profiles.where((profile) => profile.isLocal).toList();
      if (locals.isEmpty) return;
      final store = ref.read(settingsStoreProvider);
      final settings = await store.loadLocalStorageSettings();
      if (!settings.autoCheckUpdates) return;
      final network = await store.loadNetworkSettings();
      final catalog = await ref
          .read(sourceRepositoryProvider)
          .listVersions(network: network);
      if (!mounted) return;
      ({InstanceProfile profile, String? tag, String? shortSha})? outdated;
      for (final profile in locals) {
        final local = profile.local;
        if (local == null) continue;
        if (local.isRollingVersion) {
          final head = catalog.rolling;
          if (head != null && local.commitSha != head.commitSha) {
            outdated = (profile: profile, tag: null, shortSha: head.shortSha);
            break;
          }
          continue;
        }
        if (settings.sourceChannel == SourceChannel.rolling) {
          final head = catalog.rolling;
          if (head != null) {
            outdated = (profile: profile, tag: null, shortSha: head.shortSha);
            break;
          }
          continue;
        }
        final preferred =
            preferredTagForChannel(catalog.tags, settings.sourceChannel) ??
            (catalog.tags.isNotEmpty ? catalog.tags.first : null);
        if (preferred != null && local.tag != preferred.name) {
          outdated = (profile: profile, tag: preferred.name, shortSha: null);
          break;
        }
      }
      if (outdated == null || !mounted) return;
      final l10n = AppLocalizations.of(context);
      final target = outdated;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            target.tag != null
                ? l10n.localUpdateAvailable(target.tag!)
                : l10n.localUpdateAvailableRolling(target.shortSha!),
          ),
          duration: const Duration(seconds: 5),
          showCloseIcon: true,
          padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
          action: SnackBarAction(
            label: l10n.localUpdateView,
            onPressed: () {
              _showLocalSourceUpdateDialog(
                context,
                ref,
                target.profile,
                initialCatalog: catalog,
                initialChannel: settings.sourceChannel,
              );
            },
          ),
        ),
      );
    } catch (_) {
      // Background update checks are best-effort.
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final instances = ref.watch(instancesProvider);
    final localStates = ref.watch(localInstanceStatesProvider);
    final appLanguage = ref.watch(appLanguageProvider);
    final showInstanceAddress =
        ref.watch(generalSettingsProvider).value?.showInstanceAddress ?? false;
    final hasAppUpdate = ref.watch(appUpdateProvider).hasUpdate;
    final keepAliveSupported = ref.watch(keepAliveSupportedProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        leadingWidth: 72,
        titleSpacing: 12,
        leading: Padding(
          padding: const EdgeInsets.only(left: 24, top: 12, bottom: 12),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/branding/olivos.png',
              width: 40,
              height: 40,
              fit: BoxFit.cover,
            ),
          ),
        ),
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'OlivOS',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            Text(
              'Witness Union / 见证联合',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(fontSize: 12),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: isDark ? l10n.switchToLightMode : l10n.switchToDarkMode,
            onPressed: () => ref
                .read(themeModeProvider.notifier)
                .toggle(Theme.of(context).brightness),
            icon: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: AppMenuIconButton(
              buttonKey: const Key('more-menu'),
              tooltip: l10n.more,
              icon: Icons.more_vert,
              showBadge: hasAppUpdate,
              alignmentOffset: const Offset(48 - AppMenu.width, 0),
              menuChildren: [
                AppMenuItemButton(
                  key: const Key('app-update-entry'),
                  icon: Icons.system_update_outlined,
                  label: l10n.appUpdateMenuLabel,
                  showBadge: hasAppUpdate,
                  badgeKey: const Key('app-update-badge'),
                  onPressed: () => _showAppUpdateDialog(context),
                ),
                if (!localInstancesSupported) AppMenu.divider(context),
                if (localInstancesSupported) ...[
                  AppMenuItemButton(
                    key: const Key('userdata-file-manager'),
                    icon: Icons.folder_open_outlined,
                    label: l10n.fileManagerTitle,
                    onPressed: () => _openUserdataFileManager(context),
                  ),
                  AppMenu.divider(context),
                ],
                AppMenuSubmenuButton(
                  key: const Key('settings-submenu'),
                  icon: Icons.settings_outlined,
                  label: l10n.settings,
                  menuChildren: [
                    AppMenuItemButton(
                      key: const Key('general-settings'),
                      icon: Icons.settings_suggest_outlined,
                      label: l10n.generalSettings,
                      onPressed: () => _showGeneralSettingsDialog(context),
                    ),
                    AppMenuSubmenuButton(
                      key: const Key('language-submenu'),
                      icon: Icons.translate,
                      label: l10n.language,
                      menuChildren: [
                        for (final option in AppLanguage.values)
                          AppMenuItemButton(
                            key: Key('language-${option.name}'),
                            icon: null,
                            label: _languageMenuLabel(l10n, option),
                            checked: appLanguage == option,
                            onPressed: () => ref
                                .read(appLanguageProvider.notifier)
                                .setLanguage(option),
                          ),
                      ],
                    ),
                    AppMenuItemButton(
                      key: const Key('download-settings'),
                      icon: Icons.download_outlined,
                      label: l10n.downloadSettingsMenuLabel,
                      onPressed: () => _showDownloadSettingsDialog(context),
                    ),
                    if (localInstancesSupported)
                      AppMenuItemButton(
                        key: const Key('local-settings'),
                        icon: Icons.tune,
                        label: l10n.localInstancesMenuLabel,
                        onPressed: () => _showLocalSettingsDialog(context),
                      ),
                    if (keepAliveSupported)
                      AppMenuItemButton(
                        key: const Key('keep-alive-settings'),
                        icon: Icons.battery_charging_full_outlined,
                        label: l10n.keepAliveMenuLabel,
                        onPressed: () =>
                            _openKeepAliveDialog(context, guidedPrompt: false),
                      ),
                  ],
                ),
                AppMenu.divider(context),
                AppMenuItemButton(
                  icon: Icons.info_outline,
                  label: l10n.about,
                  onPressed: () => showOlivOSCompanionAboutDialog(context),
                ),
              ],
            ),
          ),
        ],
      ),
      body: instances.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            _PageMessage(message: l10n.instancesLoadFailed('$error')),
        data: (items) {
          final validIds = items.map((profile) => profile.id).toSet();
          _selectedIds.removeWhere((id) => !validIds.contains(id));
          return _InstanceListBody(
            items: items,
            batchMode: _batchMode,
            selectedIds: _selectedIds,
            localStates: localStates,
            showInstanceAddress: showInstanceAddress,
            onToggleBatchMode: _toggleBatchMode,
            onToggleSelected: _toggleSelected,
            onToggleAllSelected: _toggleAllSelected,
            onReorder: _reorderInstances,
            onDeleteSelected: () => _deleteSelected(context, ref),
            onAdd: () => _showAddDialog(context),
            onAddChoice: () => _showAddChoiceDialog(context, ref),
            onAddLocal: localInstancesSupported
                ? () => _showLocalCreateDialog(context, ref)
                : null,
            onImport: () => _importFromClipboard(context, ref),
            onImportDataPackage: localInstancesSupported
                ? () => _importDataPackage(context, ref)
                : null,
            onPickQrImage: () => _importQrFromGallery(context, ref),
            onScanQr: _supportsQrScanning ? () => _scanQr(context, ref) : null,
            onExportAll: () => _exportAll(context, ref),
            onExportAllQr: () => _exportAllQr(context, ref),
            onOpen: (profile) => _openInstance(context, ref, profile),
            onEdit: (profile) => _showEditDialog(context, ref, profile),
            onExport: (profile) => _exportSingle(context, ref, profile),
            onExportQr: (profile) => _exportSingleQr(context, ref, profile),
            onStartLocal: (profile) => _startLocal(context, ref, profile),
            onStopLocal: (profile) => _stopLocal(context, ref, profile),
            onToggleAutoStart: (profile) =>
                _toggleLocalAutoStart(context, ref, profile),
            onRenameLocal: (profile) =>
                _showLocalRenameDialog(context, ref, profile),
            onChangePort: (profile) => _changeLocalPort(context, ref, profile),
            onManagePackages: (profile) =>
                _showLocalPackagesDialog(context, profile),
            onResetCredentials: (profile) =>
                _resetLocalCredentials(context, ref, profile),
            onOpenInstanceDir: (profile) =>
                _openLocalInstanceDir(context, profile),
            onUpdateSource: (profile) =>
                _showLocalSourceUpdateDialog(context, ref, profile),
            onExportRunData: (profile) =>
                _exportLocalRunData(context, ref, profile),
            onViewLogs: (profile) => _showLocalLogsDialog(context, profile),
            onDelete: (profile) => _confirmDelete(context, ref, profile),
          );
        },
      ),
    );
  }

  void _toggleBatchMode() {
    setState(() {
      _batchMode = !_batchMode;
      if (!_batchMode) _selectedIds.clear();
    });
  }

  void _toggleSelected(String id) {
    setState(() {
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
  }

  void _toggleAllSelected() {
    final profiles = ref.read(instancesProvider).value ?? const [];
    setState(() {
      final allSelected =
          profiles.isNotEmpty &&
          profiles.every((profile) => _selectedIds.contains(profile.id));
      if (allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds.addAll(profiles.map((profile) => profile.id));
      }
    });
  }

  Future<void> _reorderInstances(int oldIndex, int newIndex) async {
    final profiles = ref.read(instancesProvider).value ?? const [];
    if (oldIndex < 0 || oldIndex >= profiles.length) return;
    if (newIndex < 0) newIndex = 0;
    if (newIndex >= profiles.length) newIndex = profiles.length - 1;
    if (newIndex == oldIndex) return;
    final updated = [...profiles];
    final moved = updated.removeAt(oldIndex);
    updated.insert(newIndex, moved);
    try {
      await ref
          .read(instancesProvider.notifier)
          .reorderProfiles(updated.map((profile) => profile.id).toList());
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).saveFailed('$error')),
        ),
      );
    }
  }

  List<InstanceProfile> _selectedProfiles(WidgetRef ref) {
    final profiles = ref.read(instancesProvider).value ?? const [];
    return profiles
        .where((profile) => _selectedIds.contains(profile.id))
        .toList();
  }

  Future<void> _deleteSelected(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final profiles = _selectedProfiles(ref);
    if (profiles.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.selectInstancesToDelete)));
      return;
    }

    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteSelectedInstancesTitle),
        content: Text(l10n.deleteSelectedConfirm(profiles.length)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.errorContainer,
              foregroundColor: scheme.error,
              side: BorderSide(color: scheme.error.withValues(alpha: 0.35)),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      for (final profile in profiles.where((profile) => profile.isLocal)) {
        try {
          await ref.read(localInstanceStatesProvider.notifier).stop(profile.id);
        } catch (_) {
          // Deleting the profile should still succeed if the process is gone.
        }
      }
      await ref
          .read(instancesProvider.notifier)
          .removeProfiles(profiles.map((profile) => profile.id));
      if (!context.mounted) return;
      setState(() {
        _selectedIds.clear();
        _batchMode = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.deletedInstances(profiles.length))),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.deleteFailed('$error'))));
    }
  }

  Future<List<InstanceConfigEntry>> _configEntries(
    WidgetRef ref,
    List<InstanceProfile> profiles,
  ) async {
    final store = ref.read(instanceStoreProvider);
    final entries = <InstanceConfigEntry>[];
    for (final profile in profiles) {
      if (profile.isLocal) continue;
      entries.add(
        InstanceConfigEntry(
          name: profile.name,
          baseUrl: profile.baseUrl,
          autoLogin: profile.autoLogin,
          password: await store.readPassword(profile.id),
        ),
      );
    }
    return entries;
  }

  Future<void> _copyConfig(
    BuildContext context,
    List<InstanceConfigEntry> entries,
    String message,
  ) async {
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(
        ClipboardData(text: ConfigTransfer.encode(entries)),
      );
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.exportFailed('$error'))));
    }
  }

  Future<void> _exportAll(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final profiles = _batchMode
        ? _selectedProfiles(ref)
        : ref.read(instancesProvider).value ?? const [];
    if (profiles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _batchMode
                ? l10n.selectInstancesToExport
                : l10n.noInstancesToExport,
          ),
        ),
      );
      return;
    }

    try {
      final entries = await _configEntries(ref, profiles);
      if (!context.mounted) return;
      if (entries.isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.localExportUnsupported)));
        return;
      }
      await _copyConfig(
        context,
        entries,
        _batchMode
            ? l10n.exportedSelectedToClipboard(entries.length)
            : l10n.exportedAllToClipboard(entries.length),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.exportFailed('$error'))));
    }
  }

  Future<void> _exportSingle(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    if (profile.isLocal) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.localExportUnsupported)));
      return;
    }
    try {
      final entries = await _configEntries(ref, [profile]);
      if (!context.mounted) return;
      await _copyConfig(
        context,
        entries,
        l10n.exportedInstanceToClipboard(profile.name),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.exportFailed('$error'))));
    }
  }

  Future<void> _exportAllQr(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final profiles = _batchMode
        ? _selectedProfiles(ref)
        : ref.read(instancesProvider).value ?? const [];
    if (profiles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _batchMode
                ? l10n.selectInstancesToExport
                : l10n.noInstancesToExport,
          ),
        ),
      );
      return;
    }

    try {
      final entries = await _configEntries(ref, profiles);
      if (!context.mounted) return;
      if (entries.isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.localExportUnsupported)));
        return;
      }
      await showConfigQrDialog(
        context,
        data: ConfigTransfer.encode(entries),
        description: _batchMode
            ? l10n.selectedInstancesQrDescription(entries.length)
            : l10n.allInstancesQrDescription(entries.length),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.qrGenerateFailed('$error'))));
    }
  }

  Future<void> _exportSingleQr(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    if (profile.isLocal) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.localExportUnsupported)));
      return;
    }
    try {
      final entries = await _configEntries(ref, [profile]);
      if (!context.mounted) return;
      await showConfigQrDialog(
        context,
        data: ConfigTransfer.encode(entries),
        description: l10n.instanceQrDescription(profile.name),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.qrGenerateFailed('$error'))));
    }
  }

  Future<void> _importFromClipboard(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.readClipboardFailed('$error'))),
      );
      return;
    }

    final text = data?.text;
    if (text == null || text.trim().isEmpty) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.clipboardEmpty)));
      return;
    }

    if (!context.mounted) return;
    await _importConfigText(context, ref, text);
  }

  Future<void> _importQrFromGallery(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final XFile? image;
    try {
      image = await ImagePicker().pickImage(source: ImageSource.gallery);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.selectImageFailed('$error'))));
      return;
    }
    if (image == null || !context.mounted) return;

    String? text;
    try {
      text = await decodeQrCodeFromImage(image.path);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.recognizeQrFailed('$error'))));
      return;
    }
    if (!context.mounted) return;
    if (text == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.noQrInImage)));
      return;
    }
    await _importConfigText(
      context,
      ref,
      text,
      title: l10n.importQrConfigTitle,
    );
  }

  Future<void> _scanQr(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        fullscreenDialog: true,
        builder: (_) => const QrScannerPage(),
      ),
    );
    if (text == null || !context.mounted) return;
    await _importConfigText(
      context,
      ref,
      text,
      title: l10n.importQrConfigTitle,
    );
  }

  Future<void> _importConfigText(
    BuildContext context,
    WidgetRef ref,
    String text, {
    String? title,
  }) async {
    final l10n = AppLocalizations.of(context);
    List<InstanceConfigEntry> entries;
    try {
      entries = ConfigTransfer.decode(text);
    } on ConfigTransferException catch (error) {
      if (!context.mounted) return;
      final detail = l10n.configTransferFailureMessage(
        error.failure,
        detail: error.detail,
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.importFailed(detail))));
      return;
    }

    if (!context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title ?? l10n.importFromClipboardTitle),
        content: Text(l10n.importConfirm(entries.length)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.importAction),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final count = await ref
          .read(instancesProvider.notifier)
          .importConfig(entries);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.importedInstances(count))));
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.importFailed('$error'))));
    }
  }

  Future<void> _showAddDialog(BuildContext context) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => const InstanceEditorDialog(),
    );
  }

  Future<void> _showAddChoiceDialog(BuildContext context, WidgetRef ref) async {
    if (!localInstancesSupported) {
      await _showAddDialog(context);
      return;
    }
    final choice = await showDialog<InstanceKind>(
      context: context,
      builder: (_) => const _AddInstanceChoiceDialog(),
    );
    if (choice == null || !context.mounted) return;
    if (choice == InstanceKind.remote) {
      await _showAddDialog(context);
    } else {
      await _showLocalCreateDialog(context, ref);
    }
  }

  Future<void> _showLocalCreateDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final profile = await showDialog<InstanceProfile>(
      context: context,
      builder: (_) => const LocalInstanceCreateDialog(),
    );
    if (profile == null || !context.mounted) return;
    _scheduleKeepAliveAutoPrompt();
    await _startLocal(context, ref, profile, openAfterStart: true);
  }

  Future<void> _showGeneralSettingsDialog(BuildContext context) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => const GeneralSettingsDialog(),
    );
  }

  Future<void> _showDownloadSettingsDialog(BuildContext context) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => const DownloadSettingsDialog(),
    );
  }

  Future<void> _showAppUpdateDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => const AppUpdateDialog(),
    );
  }

  Future<void> _openUserdataFileManager(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const UserdataFileManagerPage()),
    );
  }

  Future<void> _showLocalRenameDialog(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => LocalInstanceRenameDialog(initialName: profile.name),
    );
    if (name == null || !context.mounted) return;
    try {
      await ref
          .read(instancesProvider.notifier)
          .renameProfile(profile.id, name);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).saveFailed('$error')),
        ),
      );
    }
  }

  Future<void> _showLocalSettingsDialog(BuildContext context) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => const LocalSettingsDialog(),
    );
  }

  Future<void> _showLocalPackagesDialog(
    BuildContext context,
    InstanceProfile profile,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (_) => LocalPackageDialog(profile: profile),
    );
  }

  Future<void> _changeLocalPort(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final config = profile.local;
    if (config == null) return;
    final configStore = ref.read(localWebUiConfigStoreProvider);
    final paths = LocalInstancePaths(config);
    LocalWebUiConfig webUi;
    try {
      webUi = await configStore.read(paths);
    } catch (_) {
      webUi = LocalWebUiConfig(
        host: LocalWebUiConfig.defaultHost,
        port: config.port,
        hasExplicitPort: true,
      );
    }
    final profiles =
        ref.read(instancesProvider).value ?? const <InstanceProfile>[];
    final reservedPorts = <int>{};
    for (final other in profiles) {
      final otherConfig = other.local;
      if (other.id == profile.id || !other.isLocal || otherConfig == null) {
        continue;
      }
      var otherPort = otherConfig.port;
      try {
        otherPort = (await configStore.read(LocalInstancePaths(otherConfig)))
            .port;
      } catch (_) {
        // Fall back to the cached port when the other config is unreadable.
      }
      reservedPorts.add(otherPort);
    }
    if (!context.mounted) return;
    final newPort = await showDialog<int>(
      context: context,
      builder: (_) => LocalChangePortDialog(
        initialPort: webUi.port,
        reservedPorts: reservedPorts,
        portAvailabilityChecker: (port) =>
            configStore.isPortAvailable(webUi.host, port),
      ),
    );
    if (newPort == null || !context.mounted) return;
    final currentState =
        ref.read(localInstanceStatesProvider)[profile.id] ??
        LocalInstanceState.stopped;
    final needsStop =
        currentState.status != LocalInstanceStateStatus.stopped &&
        currentState.status != LocalInstanceStateStatus.error;
    if (needsStop) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.localChangePortConfirmTitle),
          content: Text(l10n.localChangePortRunningConfirm(profile.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              key: const Key('local-change-port-confirm-stop'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.localChangePortConfirmStop),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      try {
        await ref.read(localInstanceStatesProvider.notifier).stop(profile.id);
      } catch (error) {
        if (!context.mounted) return;
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.localStopFailed('$error'))),
        );
        return;
      }
    }
    if (!context.mounted) return;
    final InstanceProfile updated;
    try {
      updated = await ref
          .read(instancesProvider.notifier)
          .updateLocalPort(id: profile.id, port: newPort);
    } catch (error) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localChangePortFailed('$error'))),
      );
      return;
    }
    if (!context.mounted) return;
    InstanceProfile? startedProfile;
    String? restartError;
    if (needsStop) {
      try {
        final locale = Localizations.localeOf(context);
        startedProfile = await ref
            .read(localInstanceStatesProvider.notifier)
            .start(profile: updated, language: webUiLanguageForLocale(locale));
      } catch (error) {
        restartError = '$error';
      }
    }
    if (!context.mounted) return;
    final shownPort = startedProfile?.local?.port ?? newPort;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          restartError == null
              ? l10n.localChangePortUpdated(shownPort)
              : l10n.localChangePortRestartFailed(restartError),
        ),
      ),
    );
  }

  Future<void> _resetLocalCredentials(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final newPassword = await showDialog<String>(
      context: context,
      builder: (_) => const LocalResetCredentialsDialog(),
    );
    if (newPassword == null || !context.mounted) return;
    final currentState =
        ref.read(localInstanceStatesProvider)[profile.id] ??
        LocalInstanceState.stopped;
    final needsStop =
        currentState.status != LocalInstanceStateStatus.stopped &&
        currentState.status != LocalInstanceStateStatus.error;
    if (needsStop) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.localResetCredentialsConfirmTitle),
          content: Text(l10n.localResetCredentialsRunningConfirm(profile.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              key: const Key('local-reset-credentials-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.localResetCredentialsConfirmStop),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      try {
        await ref.read(localInstanceStatesProvider.notifier).stop(profile.id);
      } catch (error) {
        if (!context.mounted) return;
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.localStopFailed('$error'))),
        );
        return;
      }
    }
    if (!context.mounted) return;
    try {
      await ref
          .read(localInstanceStatesProvider.notifier)
          .resetCredentials(profile: profile, password: newPassword);
    } catch (error) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localResetCredentialsFailed('$error'))),
      );
      return;
    }
    if (!context.mounted) return;
    String? restartError;
    if (needsStop) {
      try {
        final locale = Localizations.localeOf(context);
        await ref
            .read(localInstanceStatesProvider.notifier)
            .start(profile: profile, language: webUiLanguageForLocale(locale));
      } catch (error) {
        restartError = '$error';
      }
    }
    if (!context.mounted) return;
    final copiedMessenger = messenger;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('local-reset-credentials-result-dialog'),
        title: Text(l10n.localResetCredentialsDoneTitle),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.localResetCredentialsDoneHint,
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(dialogContext)
                      .colorScheme
                      .surfaceContainerHighest
                      .withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Theme.of(dialogContext).colorScheme.outlineVariant,
                  ),
                ),
                child: SelectableText(
                  newPassword,
                  key: const Key('local-reset-credentials-password'),
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ),
              if (restartError != null) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.localResetCredentialsRestartFailed(restartError),
                  style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                    color: Theme.of(dialogContext).colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('local-reset-credentials-copy'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: newPassword));
              copiedMessenger.showSnackBar(
                SnackBar(content: Text(l10n.localResetCredentialsCopied)),
              );
            },
            child: Text(l10n.fileManagerCopy),
          ),
          FilledButton(
            key: const Key('local-reset-credentials-close'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  Future<void> _openLocalInstanceDir(
    BuildContext context,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final config = profile.local;
    if (config == null) return;
    final dir = config.instanceDir.trim();
    if (dir.isEmpty) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localOpenInstanceDirMissing(dir))),
      );
      return;
    }
    try {
      if (!Directory(dir).existsSync()) {
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.localOpenInstanceDirMissing(dir))),
        );
        return;
      }
    } catch (error) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localOpenInstanceDirFailed('$error'))),
      );
      return;
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            UserdataFileManagerPage(initialPath: p.normalize(p.absolute(dir))),
      ),
    );
  }

  Future<void> _showLocalLogsDialog(
    BuildContext context,
    InstanceProfile profile,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (_) => LocalLogsDialog(profile: profile),
    );
  }

  Future<String?> _currentAppVersion() async {
    try {
      return (await loadAppVersion()).fullVersion;
    } catch (_) {
      return null;
    }
  }

  String _exportSuggestedName(String instanceName) {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final cleaned = instanceName
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final name = cleaned.isEmpty ? 'instance' : cleaned;
    return 'olivos-$name-data-$stamp.zip';
  }

  Future<void> _exportLocalRunData(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final state =
        ref.read(localInstanceStatesProvider)[profile.id] ??
        LocalInstanceState.stopped;
    final active = state.isRunning || state.isTransitioning;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.exportRunDataTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.exportDataSensitiveWarning),
            if (active) ...[
              const SizedBox(height: 8),
              Text(l10n.exportStopConfirmMessage),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('export-run-data-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(
              active ? l10n.exportStopAndContinue : l10n.exportRunDataAction,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    if (active) {
      try {
        await ref.read(localInstanceStatesProvider.notifier).stop(profile.id);
      } catch (error) {
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.localStopFailed('$error'))),
        );
        return;
      }
    }
    if (!context.mounted) return;
    final suggested = _exportSuggestedName(profile.name);
    UserdataSaveTarget? target;
    try {
      target = await pickUserdataSaveTarget(
        suggestedName: suggested,
        mimeType: 'application/zip',
        extensions: const ['zip'],
        typeLabel: 'ZIP archive',
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.exportDataFailed('$error'))),
      );
      return;
    }
    if (target == null || !context.mounted) return;
    final progressNotifier = ValueNotifier<LocalDeploymentProgress?>(null);
    final cancellation = LocalOperationCancellation();
    var dialogOpen = true;
    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => LocalDeploymentProgressDialog(
        profileName: profile.name,
        progress: progressNotifier,
        onCancel: cancellation.cancel,
      ),
    );
    unawaited(dialogFuture.whenComplete(() => dialogOpen = false));
    try {
      final appVersion = await _currentAppVersion();
      final savedPath = await ref
          .read(localInstanceStatesProvider.notifier)
          .exportData(
            profile: profile,
            destinationPath: target.path,
            appVersion: appVersion,
            cancellation: cancellation,
            onProgress: (progress) => progressNotifier.value = progress,
          );
      if (dialogOpen && context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogOpen = false;
        await dialogFuture;
      }
      if (target.shareAfter) {
        await const SystemFileLauncher().shareFile(
          path: savedPath,
          mimeType: 'application/zip',
          title: l10n.exportRunDataAction,
        );
      }
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.exportDataDone(savedPath))),
      );
    } on LocalInstanceCancelledException {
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
        SnackBar(content: Text(l10n.localDeployCancelled)),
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
        SnackBar(content: Text(l10n.exportDataFailed('$error'))),
      );
    } finally {
      progressNotifier.dispose();
    }
  }

  Future<void> _importDataPackage(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    String? archivePath;
    try {
      archivePath = await pickDataPackageFile();
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.importDataInspectFailed('$error'))),
      );
      return;
    }
    if (archivePath == null || !context.mounted) return;
    final LocalInstanceArchiveInfo info;
    try {
      info = await ref
          .read(localInstanceStatesProvider.notifier)
          .inspectArchive(archivePath);
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.importDataInspectFailed('$error'))),
      );
      return;
    }
    if (!context.mounted) return;
    final profile = await showDialog<InstanceProfile>(
      context: context,
      builder: (_) =>
          LocalInstanceImportDialog(archivePath: archivePath!, info: info),
    );
    if (profile == null || !context.mounted) return;
    _scheduleKeepAliveAutoPrompt();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.importDataDone(profile.name)),
        duration: const Duration(seconds: 6),
        showCloseIcon: true,
        padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
        action: SnackBarAction(
          label: l10n.startLocal,
          onPressed: () {
            if (context.mounted) {
              _startLocal(context, ref, profile, openAfterStart: true);
            }
          },
        ),
      ),
    );
  }

  Future<void> _showLocalSourceUpdateDialog(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile, {
    SourceVersionCatalog? initialCatalog,
    SourceChannel? initialChannel,
  }) async {
    final result = await showDialog<LocalInstanceUpdateResult>(
      context: context,
      builder: (_) => LocalSourceUpdateDialog(
        profile: profile,
        initialCatalog: initialCatalog,
        initialChannel: initialChannel,
      ),
    );
    if (result == null || !context.mounted) return;
    final l10n = AppLocalizations.of(context);
    final local = result.profile.local;
    final label = local == null
        ? ''
        : localVersionDisplayLabel(
            l10n,
            tag: local.tag,
            commitSha: local.commitSha,
          );
    final message = result.unchanged
        ? l10n.localUpdateNoChange
        : l10n.localUpdateDone(label);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _startLocal(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile, {
    bool openAfterStart = false,
  }) async {
    if (!await prepareAndroidLocalInstanceStart(
      context: context,
      ref: ref,
      target: profile,
    )) {
      return;
    }
    if (!context.mounted) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var needsDeployment = false;
    try {
      needsDeployment = await ref
          .read(localInstanceServiceProvider)
          .requiresDeployment(profile);
    } catch (_) {
      needsDeployment = false;
    }
    if (!context.mounted) return;
    ValueNotifier<LocalDeploymentProgress?>? progressNotifier;
    Future<void>? dialogFuture;
    var dialogOpen = false;
    final cancellation = LocalOperationCancellation();
    if (needsDeployment) {
      final notifier = ValueNotifier<LocalDeploymentProgress?>(null);
      progressNotifier = notifier;
      dialogOpen = true;
      dialogFuture = showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => LocalDeploymentProgressDialog(
          profileName: profile.name,
          progress: notifier,
          onCancel: cancellation.cancel,
        ),
      );
      unawaited(dialogFuture.whenComplete(() => dialogOpen = false));
    } else {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localStartingInstance)),
      );
    }
    try {
      final locale = Localizations.localeOf(context);
      final startedProfile = await ref
          .read(localInstanceStatesProvider.notifier)
          .start(
            profile: profile,
            language: webUiLanguageForLocale(locale),
            cancellation: cancellation,
            onProgress: progressNotifier == null
                ? null
                : (progress) => progressNotifier!.value = progress,
          );
      if (dialogOpen && context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogOpen = false;
        if (dialogFuture != null) await dialogFuture;
      }
      if (!context.mounted) return;
      _scheduleKeepAliveAutoPrompt();
      if (openAfterStart) {
        await _openInstance(context, ref, startedProfile);
      }
    } on LocalInstanceCancelledException {
      if (dialogOpen && context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogOpen = false;
      }
      if (dialogFuture != null) {
        try {
          await dialogFuture;
        } catch (_) {
          // Ignore dialog dismissal errors.
        }
      }
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localDeployCancelled)),
      );
    } catch (error) {
      if (dialogOpen && context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogOpen = false;
      }
      if (dialogFuture != null) {
        try {
          await dialogFuture;
        } catch (_) {
          // Ignore dialog dismissal errors.
        }
      }
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localStartFailed('$error'))),
      );
    }
  }

  Future<void> _stopLocal(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    final state =
        ref.read(localInstanceStatesProvider)[profile.id] ??
        LocalInstanceState.stopped;
    if (state.status == LocalInstanceStateStatus.preparing ||
        state.status == LocalInstanceStateStatus.starting) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.localStopStartingConfirmTitle),
          content: Text(l10n.localStopStartingConfirmMessage(profile.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              key: const Key('local-stop-starting-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.localStopStartingConfirmAction),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    try {
      await ref.read(localInstanceStatesProvider.notifier).stop(profile.id);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.localStopped)));
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.localStopFailed('$error'))));
    }
  }

  Future<void> _showEditDialog(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    var hasStoredPassword = false;
    try {
      final password = await ref
          .read(instanceStoreProvider)
          .readPassword(profile.id);
      hasStoredPassword = password != null && password.isNotEmpty;
    } catch (_) {
      // Editing can continue even if the secure store cannot be read.
    }
    if (!context.mounted) return;
    await showDialog<bool>(
      context: context,
      builder: (_) => InstanceEditorDialog(
        profile: profile,
        hasStoredPassword: hasStoredPassword,
      ),
    );
  }

  Future<void> _toggleLocalAutoStart(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final next = !(profile.local?.autoStart ?? false);
    try {
      await ref
          .read(instancesProvider.notifier)
          .setLocalAutoStart(id: profile.id, autoStart: next);
    } catch (error) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localAutoStartUpdateFailed('$error'))),
      );
    }
  }

  Future<void> _openInstance(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    if (profile.isLocal) {
      final state =
          ref.read(localInstanceStatesProvider)[profile.id] ??
          LocalInstanceState.stopped;
      if (!state.isRunning) {
        if (state.isTransitioning) {
          final l10n = AppLocalizations.of(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                state.status == LocalInstanceStateStatus.waiting
                    ? l10n.localWaitingInstance
                    : l10n.localStartingInstance,
              ),
            ),
          );
          return;
        }
        await _startLocal(context, ref, profile, openAfterStart: true);
        return;
      }
    }
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => InstanceWebViewPage(profile: profile)),
    );
    if (context.mounted) ref.invalidate(instancesProvider);
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    InstanceProfile profile,
  ) async {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteInstanceTitle),
        content: Text(l10n.deleteInstanceConfirm(profile.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.errorContainer,
              foregroundColor: scheme.error,
              side: BorderSide(color: scheme.error.withValues(alpha: 0.35)),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      if (profile.isLocal) {
        try {
          await ref.read(localInstanceStatesProvider.notifier).stop(profile.id);
        } catch (_) {
          // Removing the profile should still succeed if the process is gone.
        }
      }
      await ref.read(instancesProvider.notifier).removeProfile(profile.id);
    }
  }
}

class _InstanceListBody extends StatefulWidget {
  const _InstanceListBody({
    required this.items,
    required this.batchMode,
    required this.selectedIds,
    required this.localStates,
    required this.showInstanceAddress,
    required this.onToggleBatchMode,
    required this.onToggleSelected,
    required this.onToggleAllSelected,
    required this.onReorder,
    required this.onDeleteSelected,
    required this.onAdd,
    required this.onAddChoice,
    required this.onAddLocal,
    required this.onImport,
    required this.onImportDataPackage,
    required this.onPickQrImage,
    required this.onScanQr,
    required this.onExportAll,
    required this.onExportAllQr,
    required this.onOpen,
    required this.onEdit,
    required this.onExport,
    required this.onExportQr,
    required this.onStartLocal,
    required this.onStopLocal,
    required this.onToggleAutoStart,
    required this.onRenameLocal,
    required this.onChangePort,
    required this.onManagePackages,
    required this.onResetCredentials,
    required this.onOpenInstanceDir,
    required this.onUpdateSource,
    required this.onExportRunData,
    required this.onViewLogs,
    required this.onDelete,
  });

  final List<InstanceProfile> items;
  final bool batchMode;
  final Set<String> selectedIds;
  final Map<String, LocalInstanceState> localStates;
  final bool showInstanceAddress;
  final VoidCallback onToggleBatchMode;
  final ValueChanged<String> onToggleSelected;
  final VoidCallback onToggleAllSelected;
  final void Function(int oldIndex, int newIndex) onReorder;
  final VoidCallback onDeleteSelected;
  final VoidCallback onAdd;
  final VoidCallback onAddChoice;
  final VoidCallback? onAddLocal;
  final VoidCallback onImport;
  final VoidCallback? onImportDataPackage;
  final VoidCallback onPickQrImage;
  final VoidCallback? onScanQr;
  final VoidCallback onExportAll;
  final VoidCallback onExportAllQr;
  final ValueChanged<InstanceProfile> onOpen;
  final ValueChanged<InstanceProfile> onEdit;
  final ValueChanged<InstanceProfile> onExport;
  final ValueChanged<InstanceProfile> onExportQr;
  final ValueChanged<InstanceProfile> onStartLocal;
  final ValueChanged<InstanceProfile> onStopLocal;
  final ValueChanged<InstanceProfile> onToggleAutoStart;
  final ValueChanged<InstanceProfile> onRenameLocal;
  final ValueChanged<InstanceProfile> onChangePort;
  final ValueChanged<InstanceProfile> onManagePackages;
  final ValueChanged<InstanceProfile> onResetCredentials;
  final ValueChanged<InstanceProfile> onOpenInstanceDir;
  final ValueChanged<InstanceProfile> onUpdateSource;
  final ValueChanged<InstanceProfile> onExportRunData;
  final ValueChanged<InstanceProfile> onViewLogs;
  final ValueChanged<InstanceProfile> onDelete;

  @override
  State<_InstanceListBody> createState() => _InstanceListBodyState();
}

class _InstanceListBodyState extends State<_InstanceListBody> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<String?> _draggingProfileId = ValueNotifier<String?>(
    null,
  );

  @override
  void didUpdateWidget(covariant _InstanceListBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!widget.batchMode || widget.items.length <= 1) &&
        _draggingProfileId.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (!widget.batchMode || widget.items.length <= 1)) {
          _draggingProfileId.value = null;
        }
      });
    }
  }

  @override
  void dispose() {
    _draggingProfileId.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Widget _contentFrame({required Widget child, required EdgeInsets padding}) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Padding(padding: padding, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fadeColor = Theme.of(context).scaffoldBackgroundColor;
    final selectedCount = widget.items
        .where((profile) => widget.selectedIds.contains(profile.id))
        .length;
    final allSelected =
        widget.items.isNotEmpty &&
        widget.items.every(
          (profile) => widget.selectedIds.contains(profile.id),
        );
    final canReorder = widget.batchMode && widget.items.length > 1;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          _contentFrame(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
            child: _SectionHeader(
              count: widget.items.length,
              batchMode: widget.batchMode,
              selectedCount: selectedCount,
              allSelected: allSelected,
              onToggleBatchMode: widget.onToggleBatchMode,
              onToggleAllSelected: widget.onToggleAllSelected,
              onDeleteSelected: widget.onDeleteSelected,
              onAdd: widget.onAdd,
              onAddChoice: widget.onAddChoice,
              onAddLocal: widget.onAddLocal,
              onImport: widget.onImport,
              onImportDataPackage: widget.onImportDataPackage,
              onPickQrImage: widget.onPickQrImage,
              onScanQr: widget.onScanQr,
              onExportAll: widget.onExportAll,
              onExportAllQr: widget.onExportAllQr,
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: widget.items.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: _EmptyState(
                      onAdd: widget.onAdd,
                      onAddChoice: widget.onAddChoice,
                      onAddLocal: widget.onAddLocal,
                      onImport: widget.onImport,
                      onImportDataPackage: widget.onImportDataPackage,
                      onPickQrImage: widget.onPickQrImage,
                      onScanQr: widget.onScanQr,
                    ),
                  )
                : Scrollbar(
                    controller: _scrollController,
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context)
                          .copyWith(scrollbars: false),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: widget.batchMode
                                ? ReorderableListView.builder(
                                    scrollController: _scrollController,
                                    padding: const EdgeInsets.only(
                                      top: 16,
                                      bottom: 24,
                                    ),
                                    buildDefaultDragHandles: false,
                                    itemCount: widget.items.length,
                                    onReorderItem: widget.onReorder,
                                    onReorderStart: (index) {
                                      if (index >= 0 &&
                                          index < widget.items.length) {
                                        _draggingProfileId.value =
                                            widget.items[index].id;
                                      }
                                    },
                                    onReorderEnd: (_) {
                                      _draggingProfileId.value = null;
                                    },
                                    proxyDecorator: (child, _, _) => Material(
                                      key: const Key('instance-drag-proxy'),
                                      type: MaterialType.transparency,
                                      child: child,
                                    ),
                                    itemBuilder: (context, index) {
                                      final profile = widget.items[index];
                                      return KeyedSubtree(
                                        key: ValueKey(profile.id),
                                        child: _contentFrame(
                                          padding: const EdgeInsets.fromLTRB(
                                            24,
                                            0,
                                            24,
                                            12,
                                          ),
                                          child: ValueListenableBuilder<String?>(
                                            valueListenable: _draggingProfileId,
                                            builder: (context, draggingId, _) =>
                                                _InstanceCard(
                                                  profile: profile,
                                                  localState: widget
                                                      .localStates[profile.id],
                                                  showAddress: widget
                                                      .showInstanceAddress,
                                                  batchMode: widget.batchMode,
                                                  selected: widget.selectedIds
                                                      .contains(profile.id),
                                                  dragging:
                                                      draggingId == profile.id,
                                                  reorderIndex: canReorder
                                                      ? index
                                                      : null,
                                                  onToggleSelected: () =>
                                                      widget.onToggleSelected(
                                                        profile.id,
                                                      ),
                                                  onOpen: () =>
                                                      widget.onOpen(profile),
                                                  onEdit: () =>
                                                      widget.onEdit(profile),
                                                  onExport: () =>
                                                      widget.onExport(profile),
                                                  onExportQr: () => widget
                                                      .onExportQr(profile),
                                                  onStartLocal: () => widget
                                                      .onStartLocal(profile),
                                                  onStopLocal: () => widget
                                                      .onStopLocal(profile),
                                                  onToggleAutoStart: () =>
                                                      widget.onToggleAutoStart(
                                                        profile,
                                                      ),
                                                  onRenameLocal: () => widget
                                                      .onRenameLocal(profile),
                                                  onChangePort: () => widget
                                                      .onChangePort(profile),
                                                  onManagePackages: () =>
                                                      widget.onManagePackages(
                                                        profile,
                                                      ),
                                                  onResetCredentials: () =>
                                                      widget.onResetCredentials(
                                                        profile,
                                                      ),
                                                  onOpenInstanceDir: () =>
                                                      widget.onOpenInstanceDir(
                                                        profile,
                                                      ),
                                                  onUpdateSource: () => widget
                                                      .onUpdateSource(profile),
                                                  onExportRunData: () => widget
                                                      .onExportRunData(profile),
                                                  onViewLogs: () => widget
                                                      .onViewLogs(profile),
                                                  onDelete: () =>
                                                      widget.onDelete(profile),
                                                ),
                                          ),
                                        ),
                                      );
                                    },
                                  )
                                : ListView.separated(
                                    controller: _scrollController,
                                    padding: const EdgeInsets.only(
                                      top: 16,
                                      bottom: 24,
                                    ),
                                    itemCount: widget.items.length,
                                    separatorBuilder: (_, _) =>
                                        const SizedBox(height: 12),
                                    itemBuilder: (context, index) {
                                      final profile = widget.items[index];
                                      return _contentFrame(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 24,
                                        ),
                                        child: _InstanceCard(
                                          profile: profile,
                                          localState:
                                              widget.localStates[profile.id],
                                          showAddress:
                                              widget.showInstanceAddress,
                                          batchMode: widget.batchMode,
                                          selected: widget.selectedIds.contains(
                                            profile.id,
                                          ),
                                          onToggleSelected: () => widget
                                              .onToggleSelected(profile.id),
                                          onOpen: () => widget.onOpen(profile),
                                          onEdit: () => widget.onEdit(profile),
                                          onExport: () =>
                                              widget.onExport(profile),
                                          onExportQr: () =>
                                              widget.onExportQr(profile),
                                          onStartLocal: () =>
                                              widget.onStartLocal(profile),
                                          onStopLocal: () =>
                                              widget.onStopLocal(profile),
                                          onToggleAutoStart: () =>
                                              widget.onToggleAutoStart(profile),
                                          onRenameLocal: () =>
                                              widget.onRenameLocal(profile),
                                          onChangePort: () =>
                                              widget.onChangePort(profile),
                                          onManagePackages: () =>
                                              widget.onManagePackages(profile),
                                          onResetCredentials: () => widget
                                              .onResetCredentials(profile),
                                          onOpenInstanceDir: () =>
                                              widget.onOpenInstanceDir(profile),
                                          onUpdateSource: () =>
                                              widget.onUpdateSource(profile),
                                          onExportRunData: () =>
                                              widget.onExportRunData(profile),
                                          onViewLogs: () =>
                                              widget.onViewLogs(profile),
                                          onDelete: () =>
                                              widget.onDelete(profile),
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      fadeColor,
                                      fadeColor.withValues(alpha: 0),
                                    ],
                                  ),
                                ),
                                child: const SizedBox(height: 16),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.count,
    required this.batchMode,
    required this.selectedCount,
    required this.allSelected,
    required this.onToggleBatchMode,
    required this.onToggleAllSelected,
    required this.onDeleteSelected,
    required this.onAdd,
    required this.onAddChoice,
    required this.onAddLocal,
    required this.onImport,
    required this.onImportDataPackage,
    required this.onPickQrImage,
    required this.onScanQr,
    required this.onExportAll,
    required this.onExportAllQr,
  });

  final int count;
  final bool batchMode;
  final int selectedCount;
  final bool allSelected;
  final VoidCallback onToggleBatchMode;
  final VoidCallback onToggleAllSelected;
  final VoidCallback onDeleteSelected;
  final VoidCallback onAdd;
  final VoidCallback onAddChoice;
  final VoidCallback? onAddLocal;
  final VoidCallback onImport;
  final VoidCallback? onImportDataPackage;
  final VoidCallback onPickQrImage;
  final VoidCallback? onScanQr;
  final VoidCallback onExportAll;
  final VoidCallback onExportAllQr;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                batchMode
                    ? l10n.selectedCount(selectedCount)
                    : (count == 0
                          ? l10n.noInstancesYet
                          : l10n.instanceCount(count)),
                style: textTheme.titleMedium,
              ),
              const SizedBox(height: 2),
              Text(
                batchMode ? l10n.batchMode : l10n.instancesTitle,
                style: textTheme.bodySmall,
              ),
            ],
          ),
        ),
        if (count > 0 || batchMode) ...[
          _ToolbarButton(
            tooltip: batchMode ? l10n.exitBatchMode : l10n.selectMultiple,
            icon: batchMode ? Icons.close : Icons.checklist,
            onPressed: onToggleBatchMode,
            foreground: scheme.onSurface,
            background: scheme.surfaceContainerHighest,
            borderColor: scheme.outline,
          ),
          if (batchMode) ...[
            const SizedBox(width: 6),
            _ToolbarButton(
              key: const Key('batch-select-all'),
              tooltip: allSelected ? l10n.deselectAll : l10n.selectAll,
              icon: allSelected ? Icons.deselect : Icons.select_all,
              enabled: count > 0,
              onPressed: onToggleAllSelected,
              foreground: scheme.onSurface,
              background: scheme.surfaceContainerHighest,
              borderColor: scheme.outline,
            ),
          ],
          const SizedBox(width: 6),
        ],
        _SplitMenuButton(
          enabled: !batchMode || selectedCount > 0,
          label: l10n.exportLabel,
          icon: Icons.file_upload_outlined,
          tooltip: l10n.exportOptions,
          onPressed: onExportAll,
          menuChildren: [
            AppMenuItemButton(
              icon: Icons.content_copy,
              label: l10n.exportToClipboard,
              onPressed: onExportAll,
            ),
            AppMenuItemButton(
              icon: Icons.qr_code_2,
              label: l10n.exportAsQrCode,
              onPressed: onExportAllQr,
            ),
          ],
        ),
        const SizedBox(width: 8),
        if (batchMode)
          _ToolbarButton(
            tooltip: l10n.deleteSelectedInstances,
            icon: Icons.delete_outline,
            enabled: selectedCount > 0,
            onPressed: onDeleteSelected,
            foreground: scheme.error,
            background: scheme.errorContainer,
            borderColor: scheme.error.withValues(alpha: 0.35),
          )
        else
          _ImportSplitMenuButton(
            primary: true,
            label: l10n.addLabel,
            icon: Icons.add,
            tooltip: l10n.addOptions,
            onPressed: onAddChoice,
            onAdd: onAdd,
            onAddLocal: onAddLocal,
            onImport: onImport,
            onImportDataPackage: onImportDataPackage,
            onPickQrImage: onPickQrImage,
            onScanQr: onScanQr,
          ),
      ],
    );
  }
}

class _ToolbarButton extends StatelessWidget {
  const _ToolbarButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.foreground,
    required this.background,
    required this.borderColor,
    this.enabled = true,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final Color foreground;
  final Color background;
  final Color borderColor;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final effectiveForeground = enabled
        ? foreground
        : foreground.withValues(alpha: 0.38);
    final effectiveBackground = enabled
        ? background
        : background.withValues(alpha: 0.5);
    final effectiveBorder = enabled
        ? borderColor
        : borderColor.withValues(alpha: 0.5);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: effectiveBackground,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: effectiveBorder),
        ),
        child: InkWell(
          onTap: enabled ? onPressed : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Icon(icon, size: 18, color: effectiveForeground),
          ),
        ),
      ),
    );
  }
}

class _ImportSplitMenuButton extends StatelessWidget {
  const _ImportSplitMenuButton({
    required this.label,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    required this.onAdd,
    this.onAddLocal,
    required this.onImport,
    this.onImportDataPackage,
    required this.onPickQrImage,
    required this.onScanQr,
    this.primary = false,
    this.showLabel = false,
  });

  final String label;
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final VoidCallback onAdd;
  final VoidCallback? onAddLocal;
  final VoidCallback onImport;
  final VoidCallback? onImportDataPackage;
  final VoidCallback onPickQrImage;
  final VoidCallback? onScanQr;
  final bool primary;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return _SplitMenuButton(
      primary: primary,
      showLabel: showLabel,
      label: label,
      icon: icon,
      tooltip: tooltip,
      onPressed: onPressed,
      menuChildren: [
        AppMenuItemButton(
          icon: Icons.add,
          label: l10n.addManually,
          onPressed: onAdd,
        ),
        if (onAddLocal != null)
          AppMenuItemButton(
            icon: Icons.add,
            label: l10n.addLocalInstance,
            onPressed: onAddLocal!,
          ),
        AppMenuItemButton(
          icon: Icons.content_paste_go,
          label: l10n.importFromClipboard,
          onPressed: onImport,
        ),
        if (onImportDataPackage != null)
          AppMenuItemButton(
            key: const Key('import-data-package'),
            icon: Icons.unarchive_outlined,
            label: l10n.importDataPackage,
            onPressed: onImportDataPackage!,
          ),
        AppMenuItemButton(
          icon: Icons.photo_library_outlined,
          label: l10n.chooseFromGallery,
          onPressed: onPickQrImage,
        ),
        if (onScanQr != null)
          AppMenuItemButton(
            icon: Icons.qr_code_scanner,
            label: l10n.scanQrCode,
            onPressed: onScanQr!,
          ),
      ],
    );
  }
}

class _SplitMenuButton extends StatelessWidget {
  const _SplitMenuButton({
    required this.label,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    required this.menuChildren,
    this.primary = false,
    this.enabled = true,
    this.showLabel = false,
  });

  final String label;
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final List<Widget> menuChildren;
  final bool primary;
  final bool enabled;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = !enabled
        ? scheme.onSurface.withValues(alpha: 0.38)
        : primary
        ? scheme.onPrimary
        : scheme.onSurface;
    final background = !enabled
        ? scheme.surfaceContainerHighest.withValues(alpha: 0.5)
        : primary
        ? scheme.primary
        : scheme.surfaceContainerHighest;
    final borderColor = !enabled
        ? scheme.outline.withValues(alpha: 0.5)
        : primary
        ? scheme.primary
        : scheme.outline;
    final dividerColor = !enabled
        ? scheme.outline.withValues(alpha: 0.5)
        : primary
        ? scheme.onPrimary.withValues(alpha: 0.35)
        : scheme.outline;

    return Material(
      color: background,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: label,
            child: InkWell(
              onTap: enabled ? onPressed : null,
              child: Padding(
                padding: showLabel
                    ? const EdgeInsets.fromLTRB(12, 8, 10, 8)
                    : const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: showLabel
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 18, color: foreground),
                          const SizedBox(width: 6),
                          Text(
                            label,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: foreground,
                            ),
                          ),
                        ],
                      )
                    : Icon(icon, size: 18, color: foreground),
              ),
            ),
          ),
          Container(width: 1, height: 18, color: dividerColor),
          AppMenuAnchor(
            alignmentOffset: const Offset(34 - AppMenu.width, 0),
            menuChildren: menuChildren,
            builder: (context, controller, child) => Tooltip(
              message: tooltip,
              child: InkWell(
                onTap: enabled
                    ? () {
                        if (controller.isOpen) {
                          controller.close();
                        } else {
                          controller.open();
                        }
                      }
                    : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 9,
                  ),
                  child: Icon(
                    Icons.keyboard_arrow_down,
                    size: 18,
                    color: foreground,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.onAdd,
    required this.onAddChoice,
    required this.onAddLocal,
    required this.onImport,
    required this.onImportDataPackage,
    required this.onPickQrImage,
    required this.onScanQr,
  });

  final VoidCallback onAdd;
  final VoidCallback onAddChoice;
  final VoidCallback? onAddLocal;
  final VoidCallback onImport;
  final VoidCallback? onImportDataPackage;
  final VoidCallback onPickQrImage;
  final VoidCallback? onScanQr;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.asset(
                    'assets/branding/olivos.png',
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  l10n.noInstancesMessage,
                  style: textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.noInstancesDescription,
                  style: textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: onAddChoice,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(l10n.addInstance),
                    ),
                    _ImportSplitMenuButton(
                      showLabel: true,
                      label: l10n.importFromClipboard,
                      icon: Icons.content_paste_go,
                      tooltip: l10n.importOptions,
                      onPressed: onImport,
                      onAdd: onAdd,
                      onAddLocal: onAddLocal,
                      onImport: onImport,
                      onImportDataPackage: onImportDataPackage,
                      onPickQrImage: onPickQrImage,
                      onScanQr: onScanQr,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InstanceCard extends StatelessWidget {
  const _InstanceCard({
    required this.profile,
    this.localState,
    required this.showAddress,
    required this.batchMode,
    required this.selected,
    this.dragging = false,
    this.reorderIndex,
    required this.onToggleSelected,
    required this.onOpen,
    required this.onEdit,
    required this.onExport,
    required this.onExportQr,
    required this.onStartLocal,
    required this.onStopLocal,
    required this.onToggleAutoStart,
    required this.onRenameLocal,
    required this.onChangePort,
    required this.onManagePackages,
    required this.onResetCredentials,
    required this.onOpenInstanceDir,
    required this.onUpdateSource,
    required this.onExportRunData,
    required this.onViewLogs,
    required this.onDelete,
  });

  final InstanceProfile profile;
  final LocalInstanceState? localState;
  final bool showAddress;
  final bool batchMode;
  final bool selected;
  final bool dragging;
  final int? reorderIndex;
  final VoidCallback onToggleSelected;
  final VoidCallback onOpen;
  final VoidCallback onEdit;
  final VoidCallback onExport;
  final VoidCallback onExportQr;
  final VoidCallback onStartLocal;
  final VoidCallback onStopLocal;
  final VoidCallback onToggleAutoStart;
  final VoidCallback onRenameLocal;
  final VoidCallback onChangePort;
  final VoidCallback onManagePackages;
  final VoidCallback onResetCredentials;
  final VoidCallback onOpenInstanceDir;
  final VoidCallback onUpdateSource;
  final VoidCallback onExportRunData;
  final VoidCallback onViewLogs;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const anchorWidth = 48.0;

    final isDark = theme.brightness == Brightness.dark;

    return AnimatedScale(
      scale: dragging ? 1.008 : 1.0,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          boxShadow: [
            BoxShadow(
              color: dragging
                  ? scheme.shadow.withValues(alpha: isDark ? 0.55 : 0.2)
                  : Colors.transparent,
              blurRadius: dragging ? 20 : 0,
              spreadRadius: dragging ? 1 : 0,
            ),
          ],
        ),
        child: Card(
          clipBehavior: Clip.antiAlias,
          color: selected
              ? scheme.primaryContainer.withValues(alpha: 0.75)
              : null,
          shape: selected
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                  side: BorderSide(color: scheme.primary),
                )
              : null,
          child: InkWell(
            onTap: batchMode ? onToggleSelected : onOpen,
            hoverColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final content = Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              clipBehavior: Clip.antiAlias,
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Image.asset(
                                'assets/branding/olivos.png',
                                fit: BoxFit.cover,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    profile.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  if (showAddress) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      profile.baseUrl,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ],
                                  if (profile.isLocal) ...[
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      children: [
                                        _Tag(label: l10n.localTag),
                                        if (profile.local?.autoStart == true)
                                          _Tag(label: l10n.localAutoStartTag),
                                        _Tag(
                                          label: _localStatusLabel(
                                            l10n,
                                            localState?.status,
                                          ),
                                          tone: _localStatusTone(
                                            localState?.status,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ] else ...[
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      children: [
                                        _Tag(label: l10n.remoteTag),
                                        if (profile.autoLogin)
                                          _Tag(label: l10n.autoLoginTag),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        );
                        final index = reorderIndex;
                        if (index == null) return content;
                        return ReorderableDelayedDragStartListener(
                          index: index,
                          child: content,
                        );
                      },
                    ),
                  ),
                  if (batchMode) ...[
                    if (reorderIndex != null)
                      ReorderableDragStartListener(
                        key: Key('instance-drag-handle-${profile.id}'),
                        index: reorderIndex!,
                        child: Tooltip(
                          message: l10n.reorderInstanceTooltip,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              Icons.drag_indicator,
                              size: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(width: 2),
                    Checkbox(
                      value: selected,
                      onChanged: (_) => onToggleSelected(),
                    ),
                  ] else
                    AppMenuIconButton(
                      icon: Icons.more_vert,
                      tooltip: l10n.moreActions,
                      alignmentOffset: const Offset(
                        anchorWidth - AppMenu.width,
                        0,
                      ),
                      menuChildren: [
                        if (profile.isLocal) ...[
                          if (localState?.status ==
                                  LocalInstanceStateStatus.running ||
                              localState?.status ==
                                  LocalInstanceStateStatus.waiting ||
                              localState?.status ==
                                  LocalInstanceStateStatus.preparing ||
                              localState?.status ==
                                  LocalInstanceStateStatus.starting)
                            AppMenuItemButton(
                              key: const Key('local-stop-action'),
                              icon: Icons.stop_circle_outlined,
                              label: l10n.stopLocal,
                              onPressed: onStopLocal,
                            ),
                          if (localState == null ||
                              localState?.status ==
                                  LocalInstanceStateStatus.stopped ||
                              localState?.status ==
                                  LocalInstanceStateStatus.error)
                            AppMenuItemButton(
                              icon: Icons.play_arrow_outlined,
                              label: l10n.startLocal,
                              onPressed: onStartLocal,
                            ),
                          AppMenuItemButton(
                            icon: Icons.drive_file_rename_outline,
                            label: l10n.localRenameAction,
                            onPressed: onRenameLocal,
                          ),
                          if (localInstancesSupported)
                            AppMenuItemButton(
                              icon: Icons.swap_horiz,
                              label: l10n.localUpdateSourceAction,
                              onPressed: onUpdateSource,
                            ),
                          AppMenuSubmenuButton(
                            key: const Key('local-manage-instance-submenu'),
                            icon: Icons.build_outlined,
                            label: l10n.localManageInstanceAction,
                            menuChildren: [
                              AppMenuItemButton(
                                key: const Key('local-change-port-action'),
                                icon: Icons.settings_ethernet_outlined,
                                label: l10n.localChangePortAction,
                                onPressed: onChangePort,
                              ),
                              AppMenuItemButton(
                                key: const Key('local-auto-start-action'),
                                icon: Icons.power_settings_new,
                                label: profile.local?.autoStart == true
                                    ? l10n.localAutoStartDisableAction
                                    : l10n.localAutoStartEnableAction,
                                onPressed: onToggleAutoStart,
                              ),
                              if (localInstancesSupported &&
                                  localPackageManagementAvailable(
                                    isRelease: profile.local?.isRelease == true,
                                  ))
                                AppMenuItemButton(
                                  icon: Icons.inventory_2_outlined,
                                  label: l10n.localPackagesAction,
                                  onPressed: onManagePackages,
                                ),
                              AppMenuItemButton(
                                key: const Key(
                                  'local-reset-credentials-action',
                                ),
                                icon: Icons.password_outlined,
                                label: l10n.localResetCredentialsAction,
                                onPressed: onResetCredentials,
                              ),
                              AppMenuItemButton(
                                key: const Key(
                                  'local-open-instance-dir-action',
                                ),
                                icon: Icons.folder_open_outlined,
                                label: l10n.localOpenInstanceDirAction,
                                onPressed: onOpenInstanceDir,
                              ),
                              AppMenuItemButton(
                                key: const Key('export-run-data-action'),
                                icon: Icons.archive_outlined,
                                label: l10n.exportRunDataAction,
                                onPressed: onExportRunData,
                              ),
                              AppMenuItemButton(
                                icon: Icons.article_outlined,
                                label: l10n.localLogsAction,
                                onPressed: onViewLogs,
                              ),
                            ],
                          ),
                          AppMenu.divider(context),
                        ] else ...[
                          AppMenuItemButton(
                            icon: Icons.edit_outlined,
                            label: l10n.editAction,
                            onPressed: onEdit,
                          ),
                          AppMenuSubmenuButton(
                            icon: Icons.file_upload_outlined,
                            label: l10n.exportLabel,
                            menuChildren: [
                              AppMenuItemButton(
                                icon: Icons.content_copy,
                                label: l10n.exportToClipboard,
                                onPressed: onExport,
                              ),
                              AppMenuItemButton(
                                icon: Icons.qr_code_2,
                                label: l10n.exportAsQrCode,
                                onPressed: onExportQr,
                              ),
                            ],
                          ),
                          AppMenu.divider(context),
                        ],
                        AppMenuItemButton(
                          icon: Icons.delete_outline,
                          label: l10n.delete,
                          onPressed: onDelete,
                          color: scheme.error,
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.label, this.tone = _TagTone.primary});

  final String label;
  final _TagTone tone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final (foreground, background, border) = switch (tone) {
      _TagTone.primary => (
        scheme.primary,
        scheme.primaryContainer,
        scheme.primary.withValues(alpha: 0.25),
      ),
      _TagTone.danger => (
        scheme.error,
        scheme.errorContainer,
        scheme.error.withValues(alpha: 0.3),
      ),
      _TagTone.warning =>
        dark
            ? (
                const Color(0xFFFFD166),
                const Color(0xFF3D3218),
                const Color(0xFF806A30),
              )
            : (
                const Color(0xFF8A5A00),
                const Color(0xFFFFF4D6),
                const Color(0xFFE0BE6A),
              ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: foreground,
          fontSize: 11,
        ),
      ),
    );
  }
}

class _PageMessage extends StatelessWidget {
  const _PageMessage({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}

class _AddInstanceChoiceDialog extends StatelessWidget {
  const _AddInstanceChoiceDialog();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l10n.addInstanceTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.addInstanceChoiceDescription,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _AddChoiceCard(
                      key: const Key('add-remote-choice'),
                      icon: Icons.cloud_outlined,
                      label: l10n.fillRemoteInstance,
                      onTap: () =>
                          Navigator.of(context).pop(InstanceKind.remote),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _AddChoiceCard(
                      key: const Key('add-local-choice'),
                      icon: Icons.computer_outlined,
                      label: l10n.addLocalInstance,
                      onTap: () =>
                          Navigator.of(context).pop(InstanceKind.local),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

class _AddChoiceCard extends StatelessWidget {
  const _AddChoiceCard({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 32, color: scheme.primary),
              const SizedBox(height: 12),
              Text(
                label,
                style: theme.textTheme.titleSmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class InstanceEditorDialog extends ConsumerStatefulWidget {
  const InstanceEditorDialog({
    super.key,
    this.profile,
    this.hasStoredPassword = false,
  });

  final InstanceProfile? profile;
  final bool hasStoredPassword;

  bool get isEditing => profile != null;

  @override
  ConsumerState<InstanceEditorDialog> createState() =>
      _InstanceEditorDialogState();
}

class _InstanceEditorDialogState extends ConsumerState<InstanceEditorDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _passwordController;

  late bool _autoLogin;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile;
    _nameController = TextEditingController(text: profile?.name ?? '');
    _urlController = TextEditingController(text: profile?.baseUrl ?? '');
    _passwordController = TextEditingController();
    _autoLogin = profile?.autoLogin ?? true;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final baseUrl = normalizeBaseUrl(_urlController.text);
    if (baseUrl == null) {
      setState(() => _error = l10n.invalidUrlError);
      return;
    }
    final password = _passwordController.text;
    if (_autoLogin && password.isEmpty && !widget.hasStoredPassword) {
      setState(() => _error = l10n.autoLoginPasswordRequiredError);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final name = _nameController.text.trim().isEmpty
          ? Uri.parse(baseUrl).host
          : _nameController.text.trim();
      final notifier = ref.read(instancesProvider.notifier);
      final newPassword = password.isEmpty ? null : password;
      final profile = widget.profile;
      if (profile != null) {
        await notifier.updateProfile(
          id: profile.id,
          name: name,
          baseUrl: baseUrl,
          autoLogin: _autoLogin,
          password: newPassword,
        );
      } else {
        await notifier.addProfile(
          name: name,
          baseUrl: baseUrl,
          autoLogin: _autoLogin,
          password: newPassword,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = l10n.saveFailed('$error');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      title: Text(
        widget.isEditing ? l10n.editInstanceTitle : l10n.addInstanceTitle,
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.isEditing
                    ? l10n.editInstanceDescription
                    : l10n.addInstanceDescription,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: l10n.nameOptionalLabel,
                  hintText: l10n.nameHint,
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _urlController,
                decoration: InputDecoration(
                  labelText: l10n.webUiAddressLabel,
                  hintText: 'http://192.168.1.10:20480',
                ),
                keyboardType: TextInputType.url,
                autocorrect: false,
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passwordController,
                decoration: InputDecoration(
                  labelText: l10n.webUiPasswordLabel,
                  helperText: widget.isEditing && widget.hasStoredPassword
                      ? l10n.passwordKeepCurrentHelper
                      : l10n.passwordSecureHelper,
                ),
                obscureText: true,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.autoLoginTitle),
                subtitle: Text(l10n.autoLoginSubtitle),
                value: _autoLogin,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _autoLogin = value),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline, size: 16, color: scheme.error),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(widget.isEditing ? l10n.save : l10n.add),
        ),
      ],
    );
  }
}

String _languageMenuLabel(AppLocalizations l10n, AppLanguage language) =>
    switch (language) {
      AppLanguage.system => l10n.followSystemLanguage,
      AppLanguage.chinese => l10n.simplifiedChinese,
      AppLanguage.english => l10n.english,
      AppLanguage.japanese => l10n.japanese,
      AppLanguage.korean => l10n.korean,
      AppLanguage.german => l10n.german,
      AppLanguage.french => l10n.french,
      AppLanguage.spanish => l10n.spanish,
      AppLanguage.italian => l10n.italian,
      AppLanguage.portuguese => l10n.portuguese,
      AppLanguage.russian => l10n.russian,
      AppLanguage.esperanto => l10n.esperanto,
    };
