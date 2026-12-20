import 'dart:async';
import 'dart:io';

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
import 'core/window_theme_service.dart';
import 'data/local_instance_runtime.dart';
import 'data/local_runtime_service_client.dart';
import 'data/local_runtime_service_host.dart';
import 'data/local_runtime_service_protocol.dart';
import 'data/settings_store.dart';
import 'features/instances/instance_list_page.dart';
import 'features/startup/launch_gate.dart';
import 'l10n/app_localizations.dart';
import 'models/app_language.dart';
import 'models/instance_profile.dart';
import 'state/instances_provider.dart';
import 'state/language_mode_provider.dart';
import 'state/local_instances_provider.dart';
import 'state/theme_mode_provider.dart';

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
  bool _exitDialogVisible = false;
  bool _trayAttemptInFlight = false;
  String? _trayIconPath;
  Timer? _trayRetryTimer;

  bool get _supportsTray =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _setupTray());
  }

  @override
  void dispose() {
    _trayRetryTimer?.cancel();
    _trayRetryTimer = null;
    super.dispose();
  }

  Future<void> _setupTray() async {
    if (!_supportsTray) return;
    TrayService.installHandler(
      onAction: _handleTrayAction,
      onCloseRequested: _handleExitRequest,
    );
    ref.listenManual(instancesProvider, (_, _) => _syncTrayMenu());
    ref.listenManual(localInstanceStatesProvider, (_, _) => _syncTrayMenu());
    try {
      final dataDirectory = await AppPaths.dataDirectory();
      final iconFile = File(p.join(dataDirectory.path, 'tray_icon.png'));
      if (!await iconFile.exists() || await iconFile.length() == 0) {
        final bytes = await rootBundle.load('assets/branding/olivos.png');
        await iconFile.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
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
        await TrayService.setCloseToTray(true);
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
    ];
    if (locals.isNotEmpty) {
      items.add(const TrayMenuItem.separator());
      for (final profile in locals) {
        final running = states[profile.id]?.isRunning ?? false;
        items.add(
          TrayMenuItem(
            id: 'toggle:${profile.id}',
            label: running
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
    if (action == 'exit') {
      await _handleExitRequest();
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
        if (state.isRunning) {
          await notifier.stop(instanceId);
        } else if (!state.isTransitioning) {
          await notifier.start(
            profile: target,
            language: Platform.localeName.toLowerCase().startsWith('zh')
                ? 'zh-CN'
                : 'en-US',
          );
        }
      } catch (_) {
        // Errors are surfaced in the main window.
      }
    }
  }

  Future<void> _handleExitRequest() async {
    if (_exitDialogVisible) return;
    final states = ref.read(localInstanceStatesProvider);
    final runningCount = states.values.where((state) => state.isRunning).length;
    if (runningCount == 0) {
      await TrayService.quitApp();
      return;
    }
    final context = _navigatorKey.currentContext;
    if (context == null) {
      await TrayService.quitApp();
      return;
    }
    _exitDialogVisible = true;
    try {
      final l10n = AppLocalizations.of(context);
      final choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.exitPromptTitle),
          content: Text(l10n.exitPromptMessage(runningCount)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('cancel'),
              child: Text(l10n.cancel),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('keep'),
              child: Text(l10n.exitKeepRunning),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop('stop'),
              child: Text(l10n.exitStopAndQuit),
            ),
          ],
        ),
      );
      if (choice == 'stop') {
        await ref.read(localInstanceStatesProvider.notifier).stopAll();
        await TrayService.quitApp();
      } else if (choice == 'keep') {
        await TrayService.quitApp();
      }
    } finally {
      _exitDialogVisible = false;
    }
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
      locale: switch (appLanguage) {
        AppLanguage.system => null,
        AppLanguage.chinese => const Locale('zh', 'CN'),
        AppLanguage.english => const Locale('en'),
      },
      supportedLocales: AppLocalizations.supportedLocales,
      localeListResolutionCallback: (locales, supportedLocales) =>
          AppLocalizations.resolveSystemLocale(locales),
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      theme: buildOlivOSTheme(Brightness.light),
      darkTheme: buildOlivOSTheme(Brightness.dark),
      themeMode: ref.watch(themeModeProvider),
      home: const _TitleBarThemeSync(
        child: LaunchGate(child: InstanceListPage()),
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
