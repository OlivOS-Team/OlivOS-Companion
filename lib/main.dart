import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'app/theme.dart';
import 'core/app_paths.dart';
import 'core/platform_capabilities.dart';
import 'core/system_ui_service.dart';
import 'core/tray_service.dart';
import 'core/webui_language.dart';
import 'core/window_close_controller.dart';
import 'core/window_theme_service.dart';
import 'data/keep_alive_service.dart';
import 'data/local_instance_runtime.dart';
import 'data/local_runtime_service_client.dart';
import 'data/local_runtime_service_host.dart';
import 'data/local_runtime_service_protocol.dart';
import 'data/settings_store.dart';
import 'features/instances/instance_list_page.dart';
import 'features/startup/launch_gate.dart';
import 'l10n/app_localizations.dart';
import 'l10n/app_localizations_delegates.dart';
import 'models/app_language.dart';
import 'models/general_settings.dart';
import 'models/instance_profile.dart';
import 'state/app_update_provider.dart';
import 'state/general_settings_provider.dart';
import 'state/instances_provider.dart';
import 'state/language_mode_provider.dart';
import 'state/local_instances_provider.dart';
import 'state/theme_mode_provider.dart';
import 'widgets/last_window_close_dialog.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppPaths.initialize();
  if (Platform.environment[runtimeServiceEnvVar] == '1' ||
      args.contains(runtimeServiceFlag)) {
    await runLocalRuntimeService();
    return;
  }

  final settingsStore = SettingsStore();
  final initialThemeMode = await settingsStore.loadThemeMode();
  final initialAppLanguage = await settingsStore.loadAppLanguage();
  final usesDesktopRuntimeService =
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  final localInstanceService = usesDesktopRuntimeService
      ? LocalInstanceServiceClient()
      : null;
  runApp(
    ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(settingsStore),
        initialThemeModeProvider.overrideWithValue(initialThemeMode),
        initialAppLanguageProvider.overrideWithValue(initialAppLanguage),
        if (localInstanceService != null)
          localInstanceServiceProvider.overrideWithValue(localInstanceService),
      ],
      child: const OlivOSCompanionApp(),
    ),
  );
}

class OlivOSCompanionApp extends ConsumerStatefulWidget {
  const OlivOSCompanionApp({super.key});

  @override
  ConsumerState<OlivOSCompanionApp> createState() => _OlivOSCompanionAppState();
}

class _OlivOSCompanionAppState extends ConsumerState<OlivOSCompanionApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  bool _trayAvailable = false;
  bool _trayAttemptInFlight = false;
  bool _quitInProgress = false;
  bool _forceExitInProgress = false;
  String? _trayIconPath;
  Timer? _trayRetryTimer;
  LocalInstanceServiceClient? _serviceClient;
  late final WindowCloseController _closeController;

  bool get _supportsTray =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    final service = ref.read(localInstanceServiceProvider);
    if (service is LocalInstanceServiceClient) {
      _serviceClient = service;
      service.onQuitRequested = _handleQuitRequested;
    }
    _closeController = WindowCloseController(
      windowCount: _currentWindowCount,
      acquireTray: _tryAcquireTray,
      trayAvailable: () => _trayAvailable,
      loadSettings: _loadGeneralSettings,
      saveSettings: (settings) =>
          ref.read(generalSettingsProvider.notifier).save(settings),
      prompt: _showLastWindowClosePrompt,
      closeWindow: _finishQuit,
      hideWindow: TrayService.hideWindow,
      exitApp: _forceExit,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_setupTrayAndRefreshVersions());
      unawaited(_maybeCheckAppUpdate());
    });
  }

  Future<void> _setupTrayAndRefreshVersions() async {
    try {
      await _setupTray();
    } catch (_) {
      // Version refresh should still run if tray setup fails.
    }
    if (!mounted) return;
    try {
      await ref.read(instancesProvider.future);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    ref.read(instancesProvider.notifier).scheduleAllVersionRefresh();
  }

  Future<void> _maybeCheckAppUpdate() async {
    try {
      final settings = await ref.read(appUpdateSettingsProvider.future);
      if (!settings.autoCheckOnStartup) return;
      if (!mounted) return;
      await ref.read(appUpdateProvider.notifier).check(silent: true);
    } catch (_) {
      // Background update checks are best-effort.
    }
  }

  @override
  void dispose() {
    _serviceClient?.onQuitRequested = null;
    _trayRetryTimer?.cancel();
    _trayRetryTimer = null;
    super.dispose();
  }

  Future<void> _setupTray() async {
    if (!_supportsTray) return;
    TrayService.installHandler(
      onAction: _handleTrayAction,
      onCloseRequested: () => _closeController.handleCloseRequested(),
    );
    ref.listenManual(instancesProvider, (_, _) => _syncTrayMenu());
    ref.listenManual(localInstanceStatesProvider, (_, _) => _syncTrayMenu());
    try {
      final dataDirectory = await AppPaths.dataDirectory();
      final bytes = await rootBundle.load('assets/branding/olivos.png');
      final data = bytes.buffer.asUint8List();
      // 文件名带上图标内容摘要，应用图标更新后不会继续使用旧缓存。
      final digest = sha256.convert(data).toString().substring(0, 12);
      final iconFile = File(
        p.join(dataDirectory.path, 'tray_icon_$digest.png'),
      );
      if (!await iconFile.exists() || await iconFile.length() != data.length) {
        await iconFile.writeAsBytes(data, flush: true);
      }
      _trayIconPath = iconFile.path;
    } catch (_) {
      _trayIconPath = null;
    }
    if (!mounted) return;
    await _tryAcquireTray();
  }

  Future<void> _tryAcquireTray() async {
    if (!_supportsTray || !mounted || _trayAttemptInFlight) return;
    _trayAttemptInFlight = true;
    try {
      final iconPath = _trayIconPath;
      if (iconPath == null) {
        _trayAvailable = false;
        await TrayService.setCloseToTray(false);
        return;
      }
      final available = await TrayService.initTray(
        iconPath: iconPath,
        tooltip: 'OlivOS Companion',
      );
      if (!mounted) return;
      if (available) {
        _trayRetryTimer?.cancel();
        _trayRetryTimer = null;
        _trayAvailable = true;
        // Close behavior is coordinated in Dart for every window; keep the
        // native automatic hide disabled so closing any window goes through
        // the shared last-window policy.
        await TrayService.setCloseToTray(false);
        _syncTrayMenu();
        return;
      }
      // Another window owns the shared tray icon; keep retrying so this
      // process takes over if the owner exits.
      _trayAvailable = false;
      await TrayService.setCloseToTray(false);
      _trayRetryTimer ??= Timer.periodic(
        const Duration(seconds: 2),
        (_) => _tryAcquireTray(),
      );
    } finally {
      _trayAttemptInFlight = false;
    }
  }

  AppLocalizations? _currentL10n() {
    final context = _navigatorKey.currentContext;
    return context == null ? null : AppLocalizations.of(context);
  }

  void _syncTrayMenu() {
    if (!_trayAvailable || !mounted) return;
    final l10n = _currentL10n();
    if (l10n == null) return;
    final profiles =
        ref.read(instancesProvider).value ?? const <InstanceProfile>[];
    final states = ref.read(localInstanceStatesProvider);
    final locals = profiles.where((profile) => profile.isLocal).toList();
    final items = <TrayMenuItem>[
      TrayMenuItem(id: 'show', label: l10n.trayShowWindow),
      TrayMenuItem(id: 'new-window', label: l10n.trayOpenNewWindow),
    ];
    if (locals.isNotEmpty) {
      items.add(const TrayMenuItem.separator());
      for (final profile in locals) {
        final state = states[profile.id];
        final active =
            state?.isRunning == true || state?.isTransitioning == true;
        items.add(
          TrayMenuItem(
            id: 'toggle:${profile.id}',
            label: active
                ? l10n.trayStopInstance(profile.name)
                : l10n.trayStartInstance(profile.name),
          ),
        );
      }
    }
    items.add(const TrayMenuItem.separator());
    items.add(TrayMenuItem(id: 'exit', label: l10n.trayExit));
    unawaited(TrayService.setTrayMenu(items));
  }

  Future<void> _handleTrayAction(String action) async {
    if (action == 'show') {
      await TrayService.showWindow();
      return;
    }
    if (action == 'new-window') {
      await _openNewWindow();
      return;
    }
    if (action == 'exit') {
      await _forceExit();
      return;
    }
    if (action.startsWith('toggle:')) {
      final instanceId = action.substring('toggle:'.length);
      final profiles =
          ref.read(instancesProvider).value ?? const <InstanceProfile>[];
      InstanceProfile? target;
      for (final profile in profiles) {
        if (profile.id == instanceId) {
          target = profile;
          break;
        }
      }
      if (target == null) return;
      final state =
          ref.read(localInstanceStatesProvider)[instanceId] ??
          LocalInstanceState.stopped;
      final notifier = ref.read(localInstanceStatesProvider.notifier);
      try {
        if (state.isRunning || state.isTransitioning) {
          await notifier.stop(instanceId);
        } else {
          await notifier.start(
            profile: target,
            language: webUiLanguageForSetting(
              ref.read(appLanguageProvider),
              systemLocaleName: Platform.localeName,
            ),
          );
        }
      } catch (_) {
        // Errors are surfaced in the main window.
      }
    }
  }

  Future<void> _openNewWindow() async {
    try {
      await Process.start(
        Platform.resolvedExecutable,
        const <String>[],
        mode: ProcessStartMode.detached,
      );
    } catch (_) {
      // Opening an additional window is best-effort.
    }
  }

  Future<void> _handleQuitRequested() => _finishQuit();

  Future<void> _finishQuit() async {
    if (_quitInProgress) return;
    _quitInProgress = true;
    await TrayService.quitApp();
  }

  /// Quits all windows and stops local instances (used by tray Quit and by
  /// the "quit" choice when closing the last window).
  Future<void> _forceExit() async {
    if (_quitInProgress || _forceExitInProgress) return;
    _forceExitInProgress = true;
    try {
      try {
        await ref.read(localInstanceStatesProvider.notifier).stopAll();
      } catch (_) {
        // Still quit even if stopping an instance fails.
      }
      final client = _serviceClient;
      if (client != null) {
        try {
          await client.quitAllWindows();
        } catch (_) {
          // The host may close the connection while broadcasting quit.
        }
      }
    } finally {
      _forceExitInProgress = false;
    }
    await _finishQuit();
  }

  Future<int> _currentWindowCount() async {
    final client = _serviceClient;
    if (client == null) return 1;
    try {
      return await client.windowCount().timeout(const Duration(seconds: 3));
    } catch (_) {
      return 1;
    }
  }

  Future<GeneralSettings> _loadGeneralSettings() async {
    try {
      final cached = ref.read(generalSettingsProvider).value;
      if (cached != null) return cached;
      return await ref
          .read(generalSettingsProvider.future)
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () => const GeneralSettings(),
          );
    } catch (_) {
      return const GeneralSettings();
    }
  }

  Future<LastWindowCloseResult?> _showLastWindowClosePrompt() async {
    final context = _navigatorKey.currentContext;
    if (context == null) {
      return const LastWindowCloseResult(
        action: CloseLastWindowAction.exit,
        dontAskAgain: false,
      );
    }
    return showDialog<LastWindowCloseResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const LastWindowCloseDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appLanguage = ref.watch(appLanguageProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncTrayMenu());
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: kOlivOSRemoteBuild
          ? 'OlivOS Companion Remote'
          : 'OlivOS Companion',
      debugShowCheckedModeBanner: false,
      locale: appLanguage.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localeListResolutionCallback: (locales, supportedLocales) =>
          AppLocalizations.resolveSystemLocale(locales),
      localizationsDelegates: appLocalizationsDelegates,
      theme: buildOlivOSTheme(Brightness.light),
      darkTheme: buildOlivOSTheme(Brightness.dark),
      themeMode: ref.watch(themeModeProvider),
      home: _TitleBarThemeSync(
        child: LaunchGate(
          onFinished: () =>
              ref.read(launchAnimationCompletedProvider).value = true,
          child: const InstanceListPage(),
        ),
      ),
    );
  }
}

/// Keeps desktop window chrome and mobile system bars in sync with the theme.
class _TitleBarThemeSync extends StatefulWidget {
  const _TitleBarThemeSync({required this.child});

  final Widget child;

  @override
  State<_TitleBarThemeSync> createState() => _TitleBarThemeSyncState();
}

class _TitleBarThemeSyncState extends State<_TitleBarThemeSync> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;

    if (defaultTargetPlatform == TargetPlatform.android) {
      SystemUiService.applyBase(
        dark: dark,
        navigationBarColor: scheme.surface,
        navigationBarDividerColor: scheme.surface,
      );
    } else {
      SystemChrome.setSystemUIOverlayStyle(
        SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          statusBarBrightness: dark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: scheme.surface,
          systemNavigationBarDividerColor: scheme.surface,
          systemNavigationBarIconBrightness: dark
              ? Brightness.light
              : Brightness.dark,
        ),
      );
    }
    unawaited(WindowThemeService.setDark(dark));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
