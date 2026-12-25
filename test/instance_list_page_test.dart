import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/data/config_transfer.dart';
import 'package:olivos_companion/data/keep_alive_service.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/local_webui_config.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/features/instances/instance_list_page.dart';
import 'package:olivos_companion/features/instances/olivos_face.dart';
import 'package:olivos_companion/features/startup/launch_gate.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/app_update_settings.dart';
import 'package:olivos_companion/models/general_settings.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/models/keep_alive_settings.dart';
import 'package:olivos_companion/models/keep_alive_state.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/state/app_update_provider.dart';
import 'package:olivos_companion/state/instances_provider.dart';
import 'package:olivos_companion/state/local_instances_provider.dart';
import 'package:olivos_companion/state/local_webui_config_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

import 'support/memory_instance_store.dart';
import 'support/test_fixtures.dart';

class _MemorySettingsStore extends SettingsStore {
  _MemorySettingsStore(
    this.generalSettings, {
    this.keepAliveDontAsk = false,
    this.localStorageSettings = const LocalStorageSettings(),
  });

  final GeneralSettings generalSettings;
  final LocalStorageSettings localStorageSettings;
  bool keepAliveDontAsk;

  @override
  Future<KeepAliveSettings> loadKeepAliveSettings() async =>
      KeepAliveSettings(dontAsk: keepAliveDontAsk);

  @override
  Future<void> saveKeepAliveDontAsk(bool dontAsk) async {
    keepAliveDontAsk = dontAsk;
  }

  @override
  Future<GeneralSettings> loadGeneralSettings() async => generalSettings;

  @override
  Future<LocalStorageSettings> loadLocalStorageSettings() async {
    return localStorageSettings;
  }

  @override
  Future<NetworkSettings> loadNetworkSettings() async {
    return const NetworkSettings();
  }
}

class _FakeAppUpdateNotifier extends AppUpdateNotifier {
  _FakeAppUpdateNotifier(this.initialState);

  final AppUpdateState initialState;

  @override
  AppUpdateState build() => initialState;
}

class _FakeKeepAliveService implements KeepAliveService {
  _FakeKeepAliveService({KeepAliveState? state, this.pendingOpen = false})
    : state =
          state ??
          const KeepAliveState(
            battery: KeepAliveFlag(on: false, detectable: true),
            autostart: KeepAliveFlag(on: false, detectable: false),
            background: KeepAliveFlag(on: false, detectable: false),
            notifications: KeepAliveFlag(on: true, detectable: true),
          );

  KeepAliveState state;
  bool pendingOpen;
  final List<String> opened = [];
  void Function()? openHandler;

  @override
  Future<KeepAliveState> getState() async => state;

  @override
  Future<bool> openItem(String id) async {
    opened.add(id);
    return true;
  }

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> takePendingOpenKeepAlive() async {
    final pending = pendingOpen;
    pendingOpen = false;
    return pending;
  }

  @override
  void setOpenHandler(void Function()? handler) {
    openHandler = handler;
  }
}

const _allEnabledState = KeepAliveState(
  battery: KeepAliveFlag(on: true, detectable: true),
  autostart: KeepAliveFlag(on: true, detectable: true),
  background: KeepAliveFlag(on: true, detectable: true),
  notifications: KeepAliveFlag(on: true, detectable: true),
);

class _MemoryLocalWebUiConfigStore extends LocalWebUiConfigStore {
  _MemoryLocalWebUiConfigStore(this.store);

  final MemoryInstanceStore store;
  final Map<String, LocalWebUiConfig> _configs = {};
  final List<({String dataDirectory, int port})> writtenPorts = [];
  bool portAvailable = true;

  @override
  Future<LocalWebUiConfig> read(LocalInstancePaths paths) async {
    final explicit = _configs[paths.dataDirectory];
    if (explicit != null) return explicit;
    for (final profile in store.profiles) {
      final local = profile.local;
      if (local == null) continue;
      if (LocalInstancePaths(local).dataDirectory == paths.dataDirectory) {
        return LocalWebUiConfig(
          host: LocalWebUiConfig.defaultHost,
          port: local.port,
          hasExplicitPort: true,
        );
      }
    }
    return const LocalWebUiConfig(
      host: LocalWebUiConfig.defaultHost,
      port: LocalWebUiConfig.defaultPort,
      hasExplicitPort: true,
    );
  }

  @override
  Future<void> writePort(LocalInstancePaths paths, int port) async {
    writtenPorts.add((dataDirectory: paths.dataDirectory, port: port));
    final previous = await read(paths);
    _configs[paths.dataDirectory] = previous.copyWith(
      port: port,
      hasExplicitPort: true,
    );
  }

  @override
  Future<bool> isPortAvailable(String host, int port) async => portAvailable;
}

class _StatefulLocalInstanceService extends LocalInstanceService {
  _StatefulLocalInstanceService(this.states);

  final Map<String, LocalInstanceState> states;
  int stopCalls = 0;
  final startCalls = <String>[];
  final resetCalls = <({String id, String password})>[];

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream =>
      Stream<Map<String, LocalInstanceState>>.value(states);

  @override
  LocalInstanceState stateOf(String instanceId) =>
      states[instanceId] ?? LocalInstanceState.stopped;

  @override
  Future<void> restoreRunningInstance() async {}

  @override
  Future<void> stopInstance(String instanceId) async {
    stopCalls++;
  }

  @override
  Future<InstanceProfile> startInstance({
    required InstanceProfile profile,
    required String password,
    String? language,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    startCalls.add(profile.id);
    return profile;
  }

  @override
  Future<void> resetInstanceCredentials(
    InstanceProfile profile,
    String newPassword, {
    LocalOperationCancellation? cancellation,
  }) async {
    resetCalls.add((id: profile.id, password: newPassword));
  }

  @override
  Future<void> stopAll() async {}

  @override
  Future<void> dispose() async {}
}

Widget _app(
  MemoryInstanceStore store, {
  GeneralSettings generalSettings = const GeneralSettings(),
  AppUpdateState? appUpdateState,
  bool keepAliveSupported = false,
  KeepAliveService? keepAliveService,
  LocalInstanceService? localInstanceService,
  LocalWebUiConfigStore? webUiConfigStore,
  bool launchAnimationCompleted = false,
  Duration keepAlivePromptDelay = const Duration(seconds: 1),
  bool keepAliveDontAsk = false,
  LocalStorageSettings localStorageSettings = const LocalStorageSettings(),
  SourceRepository? sourceRepository,
  bool withLaunchGate = false,
}) {
  return ProviderScope(
    key: UniqueKey(),
    overrides: [
      instanceStoreProvider.overrideWithValue(store),
      settingsStoreProvider.overrideWithValue(
        _MemorySettingsStore(
          generalSettings,
          keepAliveDontAsk: keepAliveDontAsk,
          localStorageSettings: localStorageSettings,
        ),
      ),
      sourceRepositoryProvider.overrideWithValue(
        sourceRepository ??
            SourceRepository(
              clientProvider: (_) async =>
                  MockClient((request) async => http.Response('[]', 200)),
            ),
      ),
      keepAliveSupportedProvider.overrideWithValue(keepAliveSupported),
      localWebUiConfigStoreProvider.overrideWithValue(
        webUiConfigStore ?? _MemoryLocalWebUiConfigStore(store),
      ),
      if (localInstanceService != null)
        localInstanceServiceProvider.overrideWithValue(localInstanceService),
      if (keepAliveService != null)
        keepAliveServiceProvider.overrideWithValue(keepAliveService),
      initialLaunchAnimationCompletedProvider.overrideWithValue(
        launchAnimationCompleted,
      ),
      keepAlivePromptDelayProvider.overrideWithValue(keepAlivePromptDelay),
      if (appUpdateState != null)
        appUpdateProvider.overrideWith(
          () => _FakeAppUpdateNotifier(appUpdateState),
        ),
    ],
    child: MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      theme: buildOlivOSTheme(Brightness.light),
      darkTheme: buildOlivOSTheme(Brightness.dark),
      themeMode: ThemeMode.light,
      home: withLaunchGate
          ? LaunchGate(child: const InstanceListPage())
          : const InstanceListPage(),
    ),
  );
}

void main() {
  testWidgets('默认隐藏实例卡片上的地址', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    expect(find.text('实例一'), findsOneWidget);
    expect(find.text(testBaseUrl), findsNothing);
    expect(find.byKey(const Key('instance-avatar-one')), findsOneWidget);
  });

  testWidgets('开启显示实例地址后卡片显示地址', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
      ],
    );
    await tester.pumpWidget(
      _app(
        store,
        generalSettings: const GeneralSettings(showInstanceAddress: true),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('实例一'), findsOneWidget);
    expect(find.text(testBaseUrl), findsOneWidget);
  });

  testWidgets('本地实例菜单支持重命名', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '旧名称',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
            instanceDir: r'D:\OlivOS\instances\local-1',
            port: 20480,
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    final scheme = Theme.of(tester.element(find.text('已停止'))).colorScheme;
    expect(tester.widget<Text>(find.text('已停止')).style?.color, scheme.error);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('启动'), findsOneWidget);
    expect(find.text('重命名'), findsOneWidget);

    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    expect(find.text('重命名实例'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('local-rename-field')), '新名称');
    await tester.tap(find.byKey(const Key('local-rename-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('新名称'), findsOneWidget);
    expect(store.profiles.single.name, '新名称');
  });

  testWidgets('发布成品本地实例菜单隐藏包管理并保留切换版本', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'release-1',
          name: '发布成品实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '',
            instanceDir: r'D:\OlivOS\instances\release-1',
            port: 20480,
            runtimeMode: LocalRuntimeMode.release,
            executablePath: r'D:\OlivOS\instances\release-1\runtime\OlivOS.exe',
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('切换版本'), findsOneWidget);
    expect(find.text('包管理'), findsNothing);
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    expect(find.text('包管理'), findsNothing);
    expect(
      find.byKey(const Key('local-open-instance-dir-action')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('export-run-data-action')), findsOneWidget);
    expect(find.text('查看日志'), findsOneWidget);
  });

  testWidgets('源码本地实例菜单保留包管理', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'source-1',
          name: '源码实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
            instanceDir: r'D:\OlivOS\instances\source-1',
            port: 20480,
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('切换版本'), findsOneWidget);
    expect(find.text('管理实例'), findsOneWidget);
    expect(find.text('包管理'), findsNothing);
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    expect(find.text('包管理'), findsOneWidget);
    expect(find.text('打开实例目录'), findsOneWidget);
    expect(find.text('导出运行数据'), findsOneWidget);
    expect(find.text('查看日志'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('包管理')).dy,
      lessThan(tester.getTopLeft(find.text('打开实例目录')).dy),
    );
    expect(
      tester.getTopLeft(find.text('打开实例目录')).dy,
      lessThan(tester.getTopLeft(find.text('导出运行数据')).dy),
    );
    expect(
      tester.getTopLeft(find.text('导出运行数据')).dy,
      lessThan(tester.getTopLeft(find.text('查看日志')).dy),
    );
  });

  testWidgets('远程实例显示远程与自动登录标签', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'remote-login',
          name: '远程一',
          baseUrl: testBaseUrl,
          autoLogin: true,
        ),
        InstanceProfile(
          id: 'remote-plain',
          name: '远程二',
          baseUrl: testBaseUrl2,
          autoLogin: false,
        ),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    expect(find.text('远程'), findsNWidgets(2));
    expect(find.text('自动登录'), findsOneWidget);
    expect(find.text('本地'), findsNothing);
  });

  testWidgets('空状态添加实例弹出远程与本地选择弹窗', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, '添加实例'));
    await tester.pumpAndSettle();

    expect(find.text('连接远程实例'), findsOneWidget);
    expect(find.text('创建本地实例'), findsOneWidget);
    expect(find.text('下载 OlivOS 并在本机部署运行'), findsNothing);

    await tester.tap(find.byKey(const Key('add-remote-choice')));
    await tester.pumpAndSettle();

    expect(find.text('连接远程实例'), findsNothing);
    expect(find.text('WebUI 地址'), findsOneWidget);
  });

  testWidgets('右上角加号同样弹出远程与本地选择弹窗', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加'));
    await tester.pumpAndSettle();

    expect(find.text('连接远程实例'), findsOneWidget);
    expect(find.text('创建本地实例'), findsOneWidget);
  });

  testWidgets('添加下拉菜单使用连接远程实例与创建本地实例文案', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加选项'));
    await tester.pumpAndSettle();

    expect(find.text('连接远程实例'), findsOneWidget);
    expect(find.text('创建本地实例'), findsOneWidget);
  });

  testWidgets('空状态使用从剪贴板导入的复用下拉菜单', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    expect(find.text('还没有 OlivOS 实例'), findsOneWidget);
    expect(find.text('添加一个 OlivOS 实例，之后可以在这里快速切换多个实例。'), findsOneWidget);
    expect(find.text('从剪贴板导入'), findsOneWidget);
    expect(find.text(olivosAppTitle), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is OlivosFaceAvatar &&
            widget.seed == olivosFaceLogoSeed &&
            widget.size == 64 &&
            !widget.backgroundGradient,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is OlivosFaceAvatar &&
            widget.seed == olivosFaceLogoSeed &&
            widget.size == 40 &&
            !widget.backgroundGradient,
      ),
      findsOneWidget,
    );

    await tester.tap(find.byIcon(Icons.keyboard_arrow_down).last);
    await tester.pumpAndSettle();

    expect(find.text('连接远程实例'), findsOneWidget);
    expect(find.text('创建本地实例'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('从数据包导入'), findsOneWidget);
  });

  testWidgets('添加下拉菜单包含从数据包导入，本地实例菜单包含导出运行数据', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
            instanceDir: r'D:\OlivOS\instances\local-1',
            port: 20480,
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加选项'));
    await tester.pumpAndSettle();
    expect(find.text('从数据包导入'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    expect(find.text('导出运行数据'), findsOneWidget);

    await tester.tap(find.text('导出运行数据'));
    await tester.pumpAndSettle();
    expect(find.text('压缩包包含账号与插件配置等敏感信息，请妥善保管。'), findsOneWidget);
    expect(find.byKey(const Key('export-run-data-confirm')), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('export-run-data-confirm')), findsNothing);
  });

  testWidgets('更多菜单顶层包含文件管理器入口', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('userdata-file-manager')), findsOneWidget);
    expect(find.text('文件管理器'), findsOneWidget);
    expect(find.byKey(const Key('settings-submenu')), findsOneWidget);
  });

  testWidgets('更多菜单的更新入口位于文件管理器之上并可打开更新弹窗', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        store,
        appUpdateState: const AppUpdateState(
          checked: true,
          currentVersion: '0.9.0+17',
          channel: AppUpdateChannel.stable,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-update-entry')), findsOneWidget);
    expect(find.text('更新'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('app-update-entry'))).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const Key('userdata-file-manager'))).dy,
      ),
    );

    await tester.tap(find.byKey(const Key('app-update-entry')));
    await tester.pumpAndSettle();
    expect(find.text('软件更新'), findsOneWidget);
    expect(find.byKey(const Key('update-open-releases')), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-close')));
    await tester.pumpAndSettle();
    expect(find.text('软件更新'), findsNothing);
  });

  testWidgets('有新版本时更多菜单图标显示角标', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        store,
        appUpdateState: const AppUpdateState(
          checked: true,
          currentVersion: '0.9.0+17',
          channel: AppUpdateChannel.stable,
          hasUpdate: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-menu-badge')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('more-menu')),
        matching: find.byKey(const Key('app-menu-badge')),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-update-badge')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('app-update-entry')),
        matching: find.byKey(const Key('app-update-badge')),
      ),
      findsOneWidget,
    );
  });

  testWidgets('无更新时更多菜单图标不显示角标', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        store,
        appUpdateState: const AppUpdateState(
          checked: true,
          currentVersion: '0.9.0+17',
          channel: AppUpdateChannel.stable,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-menu-badge')), findsNothing);
    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-update-badge')), findsNothing);
  });

  testWidgets('批量模式导出只包含选中实例', (tester) async {
    final clipboardCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') clipboardCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();
    await tester.tap(find.text('实例二'));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.file_upload_outlined));
    await tester.pumpAndSettle();

    expect(clipboardCalls, hasLength(1));
    final text = (clipboardCalls.single.arguments as Map)['text'] as String;
    final entries = ConfigTransfer.decode(text);
    expect(entries, hasLength(1));
    expect(entries.single.name, '实例二');
    expect(find.textContaining('已导出选中的 1 个实例'), findsOneWidget);
  });

  testWidgets('批量模式可以选择并删除选中实例', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(find.text('已选择 0 个'), findsOneWidget);

    await tester.tap(find.text('实例一'));
    await tester.pump();
    expect(find.text('已选择 1 个'), findsOneWidget);

    await tester.tap(find.byType(Checkbox).last);
    await tester.pump();
    expect(find.text('已选择 2 个'), findsOneWidget);

    await tester.tap(find.byTooltip('删除选中的实例'));
    await tester.pumpAndSettle();
    expect(find.text('删除选中实例'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(store.profiles, isEmpty);
    expect(find.text('还没有 OlivOS 实例'), findsOneWidget);
  });

  testWidgets('批量模式全选按钮位于退出按钮右侧并支持全选与取消全选', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('batch-select-all')), findsNothing);
    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();

    final closeRect = tester.getRect(find.byIcon(Icons.close));
    final selectAllRect = tester.getRect(
      find.byKey(const Key('batch-select-all')),
    );
    expect(selectAllRect.left, greaterThan(closeRect.left));
    expect(
      (selectAllRect.center.dy - closeRect.center.dy).abs(),
      lessThanOrEqualTo(1),
    );

    await tester.tap(find.byKey(const Key('batch-select-all')));
    await tester.pump();
    expect(find.text('已选择 2 个'), findsOneWidget);
    for (final checkbox in tester.widgetList<Checkbox>(find.byType(Checkbox))) {
      expect(checkbox.value, isTrue);
    }
    expect(find.byIcon(Icons.deselect), findsOneWidget);

    await tester.tap(find.byKey(const Key('batch-select-all')));
    await tester.pump();
    expect(find.text('已选择 0 个'), findsOneWidget);
    for (final checkbox in tester.widgetList<Checkbox>(find.byType(Checkbox))) {
      expect(checkbox.value, isFalse);
    }
    expect(find.byIcon(Icons.select_all), findsOneWidget);
  });

  testWidgets('批量模式通过拖动手柄调整实例顺序并持久化', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('instance-drag-handle-one')), findsNothing);
    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();

    final handle = find.byKey(const Key('instance-drag-handle-one'));
    expect(handle, findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(store.profiles.map((profile) => profile.id), ['two', 'one']);
    expect(find.text('实例一'), findsOneWidget);
    expect(find.text('实例二'), findsOneWidget);
  });

  testWidgets('批量模式长按卡片可拖动排序且不改变选中状态', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('实例一')),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(store.profiles.map((profile) => profile.id), ['two', 'one']);
    expect(find.text('已选择 0 个'), findsOneWidget);
  });

  testWidgets('拖动卡片使用透明代理与对称悬浮阴影而非整行背景条', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();

    final handle = find.byKey(const Key('instance-drag-handle-one'));
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();

    final proxy = find.byKey(const Key('instance-drag-proxy'));
    expect(proxy, findsOneWidget);
    expect(tester.widget<Material>(proxy).type, MaterialType.transparency);
    final shadowContainer = find.descendant(
      of: proxy,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is AnimatedContainer &&
            widget.decoration is BoxDecoration &&
            ((widget.decoration! as BoxDecoration).boxShadow?.isNotEmpty ??
                false),
      ),
    );
    expect(shadowContainer, findsOneWidget);
    final decoration =
        tester.widget<AnimatedContainer>(shadowContainer).decoration
            as BoxDecoration;
    final shadow = decoration.boxShadow!.single;
    expect(shadow.offset, Offset.zero);
    expect(shadow.color.a, greaterThan(0));
    expect(shadow.blurRadius, greaterThan(0));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('instance-drag-proxy')), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is AnimatedContainer &&
            widget.decoration is BoxDecoration &&
            ((widget.decoration! as BoxDecoration).boxShadow ?? const []).any(
              (shadow) => shadow.color.a > 0,
            ),
      ),
      findsNothing,
    );
  });

  testWidgets('后台保活入口仅在支持时显示于设置子菜单末尾', (tester) async {
    final store = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        store,
        keepAliveSupported: false,
        keepAliveService: _FakeKeepAliveService(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-submenu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('keep-alive-settings')), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    final service = _FakeKeepAliveService(state: _allEnabledState);
    await tester.pumpWidget(
      _app(store, keepAliveSupported: true, keepAliveService: service),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-submenu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('keep-alive-settings')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('local-settings'))).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const Key('keep-alive-settings'))).dy,
      ),
    );
    await tester.tap(find.byKey(const Key('keep-alive-settings')));
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsOneWidget);
    expect(find.byKey(const Key('keep-alive-dont-ask')), findsNothing);
    await tester.tap(find.byKey(const Key('keep-alive-done')));
    await tester.pumpAndSettle();
  });

  testWidgets('开屏未完成时不自动弹出保活引导，完成后延迟一秒弹出', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final service = _FakeKeepAliveService();
    await tester.pumpWidget(
      _app(
        store,
        keepAliveSupported: true,
        keepAliveService: service,
        launchAnimationCompleted: false,
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsNothing);

    await tester.pumpWidget(
      _app(
        store,
        keepAliveSupported: true,
        keepAliveService: service,
        launchAnimationCompleted: true,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('后台保活'), findsNothing);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    expect(find.text('后台保活'), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsOneWidget);
    expect(find.byKey(const Key('keep-alive-dont-ask')), findsOneWidget);

    await tester.tap(find.byKey(const Key('keep-alive-done')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('后台保活'), findsNothing);
  });

  testWidgets('全部已开启、不再提示或无本地实例时不自动弹出', (tester) async {
    final emptyStore = MemoryInstanceStore();
    final service = _FakeKeepAliveService();
    await tester.pumpWidget(
      _app(
        emptyStore,
        keepAliveSupported: true,
        keepAliveService: service,
        launchAnimationCompleted: true,
        keepAlivePromptDelay: Duration.zero,
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsNothing);

    final localStore = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final allOnService = _FakeKeepAliveService(state: _allEnabledState);
    await tester.pumpWidget(
      _app(
        localStore,
        keepAliveSupported: true,
        keepAliveService: allOnService,
        launchAnimationCompleted: true,
        keepAlivePromptDelay: Duration.zero,
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsNothing);

    await tester.pumpWidget(
      _app(
        localStore,
        keepAliveSupported: true,
        keepAliveService: service,
        launchAnimationCompleted: true,
        keepAlivePromptDelay: Duration.zero,
        keepAliveDontAsk: true,
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsNothing);
  });

  testWidgets('通知栏保活设置请求直接打开手动弹窗', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final service = _FakeKeepAliveService(pendingOpen: true);
    await tester.pumpWidget(
      _app(
        store,
        keepAliveSupported: true,
        keepAliveService: service,
        launchAnimationCompleted: true,
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsOneWidget);
    expect(find.byKey(const Key('keep-alive-dont-ask')), findsNothing);
  });

  testWidgets('准备中或启动中的本地实例菜单显示停止并先弹二次确认', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final service = _StatefulLocalInstanceService({
      'local-1': const LocalInstanceState(
        status: LocalInstanceStateStatus.starting,
      ),
    });
    await tester.pumpWidget(_app(store, localInstanceService: service));
    await tester.pumpAndSettle();
    expect(find.text('启动中'), findsOneWidget);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local-stop-action')), findsOneWidget);
    expect(find.text('启动'), findsNothing);

    await tester.tap(find.byKey(const Key('local-stop-action')));
    await tester.pumpAndSettle();
    expect(find.text('中断启动实例？'), findsOneWidget);
    expect(
      find.byKey(const Key('local-stop-starting-confirm')),
      findsOneWidget,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(service.stopCalls, 0);
    expect(find.text('中断启动实例？'), findsNothing);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-stop-action')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-stop-starting-confirm')));
    await tester.pumpAndSettle();
    expect(service.stopCalls, 1);
  });

  testWidgets('本地实例管理子菜单包含打开实例目录并提示目录不存在', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/olivos-missing-instance-dir-for-test',
            port: 20480,
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('切换版本')).dy,
      lessThan(tester.getTopLeft(find.text('管理实例')).dy),
    );
    expect(
      tester.getTopLeft(find.text('管理实例')).dy,
      lessThan(tester.getTopLeft(find.text('删除')).dy),
    );
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(const Key('local-change-port-action'))).dy,
      greaterThan(tester.getTopLeft(find.text('包管理')).dy),
    );
    expect(
      tester.getTopLeft(find.byKey(const Key('local-change-port-action'))).dy,
      lessThan(
        tester
            .getTopLeft(find.byKey(const Key('local-reset-credentials-action')))
            .dy,
      ),
    );
    await tester.tap(find.byKey(const Key('local-open-instance-dir-action')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('实例目录不存在：/olivos-missing-instance-dir-for-test'),
      findsOneWidget,
    );
    expect(find.text('文件管理器'), findsNothing);
  });

  testWidgets('停止状态修改端口更新实例地址并保存', (tester) async {
    const newPort = 23456;
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final service = _StatefulLocalInstanceService({
      'local-1': LocalInstanceState.stopped,
    });
    final webUiConfigStore = _MemoryLocalWebUiConfigStore(store);
    await tester.pumpWidget(
      _app(
        store,
        localInstanceService: service,
        webUiConfigStore: webUiConfigStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-change-port-action')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('local-change-port-field')),
      '$newPort',
    );
    await tester.tap(find.byKey(const Key('local-change-port-confirm')));
    await tester.pumpAndSettle();

    final saved = store.profiles.single;
    expect(saved.local!.port, newPort);
    expect(saved.baseUrl, 'http://127.0.0.1:$newPort');
    expect(webUiConfigStore.writtenPorts.single.port, newPort);
    expect(find.text('端口已修改为 $newPort'), findsOneWidget);
    expect(service.stopCalls, 0);
    expect(service.startCalls, isEmpty);
  });

  testWidgets('运行中修改端口先确认停止并在修改后自动重启', (tester) async {
    const newPort = 23457;
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
      initialPasswords: const {'local-1': 'old-password'},
    );
    final service = _StatefulLocalInstanceService({
      'local-1': const LocalInstanceState(
        status: LocalInstanceStateStatus.running,
      ),
    });
    final webUiConfigStore = _MemoryLocalWebUiConfigStore(store);
    await tester.pumpWidget(
      _app(
        store,
        localInstanceService: service,
        webUiConfigStore: webUiConfigStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-change-port-action')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('local-change-port-field')),
      '$newPort',
    );
    await tester.tap(find.byKey(const Key('local-change-port-confirm')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('local-change-port-confirm-stop')),
      findsOneWidget,
    );
    expect(service.stopCalls, 0);
    expect(service.startCalls, isEmpty);

    await tester.tap(find.byKey(const Key('local-change-port-confirm-stop')));
    await tester.pumpAndSettle();

    final saved = store.profiles.single;
    expect(saved.local!.port, newPort);
    expect(saved.baseUrl, 'http://127.0.0.1:$newPort');
    expect(webUiConfigStore.writtenPorts.single.port, newPort);
    expect(service.stopCalls, 1);
    expect(service.startCalls, ['local-1']);
    expect(find.text('端口已修改为 $newPort'), findsOneWidget);
  });

  testWidgets('停止状态重置登录凭证保存新密码并展示结果', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
      initialPasswords: const {'local-1': 'old-password'},
    );
    final service = _StatefulLocalInstanceService({
      'local-1': LocalInstanceState.stopped,
    });
    await tester.pumpWidget(_app(store, localInstanceService: service));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    expect(
      tester
          .getTopLeft(find.byKey(const Key('local-reset-credentials-action')))
          .dy,
      lessThan(
        tester
            .getTopLeft(find.byKey(const Key('local-open-instance-dir-action')))
            .dy,
      ),
    );
    await tester.tap(find.byKey(const Key('local-reset-credentials-action')));
    await tester.pumpAndSettle();
    expect(find.text('重置登录凭证'), findsWidgets);
    await tester.enterText(
      find.byKey(const Key('local-reset-credentials-password-input')),
      'new-password-123',
    );
    await tester.tap(find.byKey(const Key('local-reset-credentials-submit')));
    await tester.pumpAndSettle();

    expect(service.resetCalls.single.password, 'new-password-123');
    expect(store.passwords['local-1'], 'new-password-123');
    expect(service.startCalls, isEmpty);
    expect(
      find.byKey(const Key('local-reset-credentials-result-dialog')),
      findsOneWidget,
    );
    expect(find.text('new-password-123'), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-reset-credentials-close')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('local-reset-credentials-result-dialog')),
      findsNothing,
    );
  });

  testWidgets('运行中重置登录凭证在密码确认后弹停止确认并自动重启', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
      initialPasswords: const {'local-1': 'old-password'},
    );
    final service = _StatefulLocalInstanceService({
      'local-1': const LocalInstanceState(
        status: LocalInstanceStateStatus.running,
      ),
    });
    await tester.pumpWidget(_app(store, localInstanceService: service));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-reset-credentials-action')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('local-reset-credentials-password-input')),
      'new-password-456',
    );
    await tester.tap(find.byKey(const Key('local-reset-credentials-submit')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('local-reset-credentials-confirm')),
      findsOneWidget,
    );
    expect(service.stopCalls, 0);
    expect(service.resetCalls, isEmpty);

    await tester.tap(find.byKey(const Key('local-reset-credentials-confirm')));
    await tester.pumpAndSettle();
    expect(service.stopCalls, 1);
    expect(service.resetCalls.single.password, 'new-password-456');
    expect(service.startCalls, ['local-1']);
    expect(store.passwords['local-1'], 'new-password-456');
    expect(
      find.byKey(const Key('local-reset-credentials-result-dialog')),
      findsOneWidget,
    );
  });

  testWidgets('自动检查提示滚动实例的 main 新提交', (tester) async {
    const oldSha = '1111111111111111111111111111111111111111';
    const newSha = '2222222222222222222222222222222222222222';
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'main-1',
          name: 'main 实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: 'main',
            commitSha: oldSha,
            sourceDir: '/sources/main@old',
            instanceDir: '/instances/main-1',
            port: 20480,
          ),
        ),
      ],
    );
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': newSha,
              'commit': {
                'tree': {'sha': 'main-tree'},
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'name': '1.0.8',
              'commit': {'sha': 'b'},
            },
          ]),
          200,
        );
      }),
    );
    await tester.pumpWidget(_app(store, sourceRepository: repository));
    await tester.pumpAndSettle();

    expect(find.textContaining('有可用的 OlivOS 更新：main（2222222）'), findsOneWidget);
    final closeButton = find.ancestor(
      of: find.byIcon(Icons.close),
      matching: find.byType(IconButton),
    );
    expect(closeButton, findsOneWidget);
    final snackBarRect = tester.getRect(find.byType(SnackBar));
    final closeRect = tester.getRect(closeButton);
    expect(snackBarRect.right - closeRect.right, greaterThanOrEqualTo(8));
  });

  testWidgets('滚动实例始终跟踪 main，不被稳定版渠道劝退', (tester) async {
    const newSha = '2222222222222222222222222222222222222222';
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'main-1',
          name: 'main 实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: 'main',
            commitSha: newSha,
            sourceDir: '/sources/main@new',
            instanceDir: '/instances/main-1',
            port: 20480,
          ),
        ),
      ],
    );
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': newSha,
              'commit': {
                'tree': {'sha': 'main-tree'},
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'name': '1.0.8',
              'commit': {'sha': 'b'},
            },
          ]),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      _app(
        store,
        sourceRepository: repository,
        localStorageSettings: const LocalStorageSettings(
          sourceChannel: SourceChannel.stable,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('有可用的 OlivOS 更新'), findsNothing);
  });

  testWidgets('滚动渠道下普通 tag 实例提示升级到 main', (tester) async {
    const newSha = '2222222222222222222222222222222222222222';
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'tag-1',
          name: 'tag 实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8',
            sourceDir: '/sources/1.0.8',
            instanceDir: '/instances/tag-1',
            port: 20480,
          ),
        ),
      ],
    );
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': newSha,
              'commit': {
                'tree': {'sha': 'main-tree'},
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'name': '1.0.8',
              'commit': {'sha': 'b'},
            },
          ]),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      _app(
        store,
        sourceRepository: repository,
        localStorageSettings: const LocalStorageSettings(
          sourceChannel: SourceChannel.rolling,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('有可用的 OlivOS 更新：main（2222222）'), findsOneWidget);
  });

  testWidgets('点击更新提示的查看直接展示已获取的版本列表', (tester) async {
    const oldSha = '1111111111111111111111111111111111111111';
    const newSha = '2222222222222222222222222222222222222222';
    final pending = Completer<http.Response>();
    var hang = false;
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'main-1',
          name: 'main 实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: 'main',
            commitSha: oldSha,
            sourceDir: '/sources/main@old',
            instanceDir: '/instances/main-1',
            port: 20480,
          ),
        ),
      ],
    );
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (hang) return pending.future;
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': newSha,
              'commit': {
                'tree': {'sha': 'main-tree'},
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'name': '1.0.8',
              'commit': {'sha': 'b'},
            },
          ]),
          200,
        );
      }),
    );
    await tester.pumpWidget(_app(store, sourceRepository: repository));
    await tester.pumpAndSettle();
    expect(find.textContaining('有可用的 OlivOS 更新：main（2222222）'), findsOneWidget);

    hang = true;
    await tester.tap(find.text('查看'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('切换版本 - main 实例'), findsOneWidget);
    expect(find.textContaining('main · 滚动（最新 2222222）'), findsOneWidget);
    expect(find.text('正在获取版本列表…'), findsNothing);

    await tester.tap(find.byKey(const Key('local-update-cancel')));
    await tester.pumpAndSettle();
    pending.complete(http.Response('[]', 500));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('开屏结束后更新提示只弹出一次且首次点击查看即可打开弹窗', (tester) async {
    const oldSha = '1111111111111111111111111111111111111111';
    const newSha = '2222222222222222222222222222222222222222';
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'main-1',
          name: 'main 实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: 'main',
            commitSha: oldSha,
            sourceDir: '/sources/main@old',
            instanceDir: '/instances/main-1',
            port: 20480,
          ),
        ),
      ],
    );
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': newSha,
              'commit': {
                'tree': {'sha': 'main-tree'},
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'name': '1.0.8',
              'commit': {'sha': 'b'},
            },
          ]),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      _app(store, sourceRepository: repository, withLaunchGate: true),
    );
    expect(find.byKey(const Key('launch-splash')), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byKey(const Key('launch-splash')), findsNothing);
    expect(find.textContaining('有可用的 OlivOS 更新'), findsOneWidget);

    await tester.tap(find.text('查看'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('切换版本 - main 实例'), findsOneWidget);

    await tester.tap(find.byKey(const Key('local-update-cancel')));
    await tester.pumpAndSettle();
    expect(find.textContaining('有可用的 OlivOS 更新'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理实例菜单可切换自动启动并在卡片显示标签', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(store));
    await tester.pumpAndSettle();
    expect(find.text('自动启动'), findsNothing);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    expect(find.text('启用自动启动'), findsOneWidget);
    await tester.tap(find.text('启用自动启动'));
    await tester.pumpAndSettle();

    expect(store.profiles.single.local!.autoStart, isTrue);
    expect(find.text('自动启动'), findsOneWidget);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('local-manage-instance-submenu')));
    await tester.pumpAndSettle();
    expect(find.text('关闭自动启动'), findsOneWidget);
    await tester.tap(find.text('关闭自动启动'));
    await tester.pumpAndSettle();

    expect(store.profiles.single.local!.autoStart, isFalse);
    expect(find.text('自动启动'), findsNothing);
  });

  testWidgets('等待中标签位于自动启动标签之后且可直接取消排队', (tester) async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '/src',
            instanceDir: '/inst/local-1',
            port: 20480,
            autoStart: true,
          ),
        ),
      ],
    );
    final service = _StatefulLocalInstanceService({
      'local-1': const LocalInstanceState(
        status: LocalInstanceStateStatus.waiting,
      ),
    });
    await tester.pumpWidget(_app(store, localInstanceService: service));
    await tester.pumpAndSettle();

    final localTag = tester.getTopLeft(find.text('本地'));
    final autoTag = tester.getTopLeft(find.text('自动启动'));
    final statusTag = tester.getTopLeft(find.text('等待中'));
    expect(localTag.dx, lessThan(autoTag.dx));
    expect(autoTag.dx, lessThan(statusTag.dx));

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local-stop-action')), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-stop-action')));
    await tester.pumpAndSettle();
    expect(find.text('中断启动实例？'), findsNothing);
    expect(service.stopCalls, 1);
  });
}
