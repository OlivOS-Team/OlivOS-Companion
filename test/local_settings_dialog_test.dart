import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/core/app_paths.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/local/local_settings_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/state/directory_picker_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.supportPath);

  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

class _MemorySettingsStore extends SettingsStore {
  _MemorySettingsStore({
    this.initialLocalSettings = const LocalStorageSettings(),
  });

  final LocalStorageSettings initialLocalSettings;
  LocalStorageSettings? savedLocalSettings;
  NetworkSettings? savedNetworkSettings;

  @override
  Future<LocalStorageSettings> loadLocalStorageSettings() async {
    return initialLocalSettings;
  }

  @override
  Future<void> saveLocalStorageSettings(LocalStorageSettings settings) async {
    savedLocalSettings = settings;
  }

  @override
  Future<NetworkSettings> loadNetworkSettings() async {
    return const NetworkSettings();
  }

  @override
  Future<void> saveNetworkSettings(NetworkSettings settings) async {
    savedNetworkSettings = settings;
  }
}

Widget _app({bool? androidRuntimeOverride}) {
  return MaterialApp(
    locale: const Locale('zh', 'CN'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: [
      ...GlobalMaterialLocalizations.delegates,
      AppLocalizations.delegate,
    ],
    theme: buildOlivOSTheme(Brightness.light),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: FilledButton(
            key: const Key('open-settings'),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => LocalSettingsDialog(
                androidRuntimeOverride: androidRuntimeOverride,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  late PathProviderPlatform originalPathProvider;

  setUp(() {
    originalPathProvider = PathProviderPlatform.instance;
    AppPaths.resetForTesting();
  });

  tearDown(() {
    PathProviderPlatform.instance = originalPathProvider;
    AppPaths.resetForTesting();
  });

  Future<Directory> initAppPaths(WidgetTester tester) async {
    final temp = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(
        'olivos-settings-test-',
      );
      await AppPaths.initialize(
        environment: AppPathsEnvironment(
          isWindows: true,
          resolvedExecutable: p.join(
            dir.path,
            'install',
            'olivos_companion.exe',
          ),
          environment: const {},
          pathProvider: _FakePathProvider(p.join(dir.path, 'support')),
        ),
      );
      return dir;
    }))!;
    addTearDown(() async => temp.delete(recursive: true));
    return temp;
  }

  testWidgets('打开本地实例设置弹窗不报错', (tester) async {
    await initAppPaths(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
        ],
        child: _app(),
      ),
    );
    await tester.tap(find.byKey(const Key('open-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('本地实例设置'), findsOneWidget);
    expect(find.text('开机自启动'), findsNothing);
    expect(find.text('代理设置'), findsNothing);
    expect(find.text('Python 相关下载'), findsNothing);
    expect(find.text('GitHub 相关下载'), findsNothing);
    expect(find.text('自动检查版本更新'), findsOneWidget);
  });

  testWidgets('本地实例设置保存只写入本地设置而不覆盖网络设置', (tester) async {
    await initAppPaths(tester);
    final store = _MemorySettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: _app(),
      ),
    );
    await tester.tap(find.byKey(const Key('open-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('自动检查版本更新'));
    await tester.tap(find.text('自动检查版本更新'));
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.savedLocalSettings?.autoCheckUpdates, isFalse);
    expect(store.savedNetworkSettings, isNull);
  });

  testWidgets('本地目录字段显示当前值并支持目录选择器', (tester) async {
    final temp = await initAppPaths(tester);
    final defaultRoot = p.join(temp.path, 'install', 'userdata', 'olivos');
    final picked = p.join(temp.path, 'picked-sources');
    String? requestedInitialDirectory;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          directoryPickerProvider.overrideWithValue(({
            String? initialDirectory,
          }) async {
            requestedInitialDirectory = initialDirectory;
            return picked;
          }),
        ],
        child: _app(),
      ),
    );
    await tester.tap(find.byKey(const Key('open-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final sourcesField = tester.widget<TextField>(
      find.byKey(const Key('local-sources-dir')),
    );
    expect(sourcesField.readOnly, isTrue);
    expect(sourcesField.controller!.text, p.join(defaultRoot, 'sources'));
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('local-instances-dir')))
          .controller!
          .text,
      p.join(defaultRoot, 'instances'),
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('local-runtime-dir')))
          .controller!
          .text,
      p.join(defaultRoot, 'runtimes'),
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('local-cache-dir')))
          .controller!
          .text,
      p.join(defaultRoot, 'cache'),
    );

    await tester.ensureVisible(find.byKey(const Key('local-sources-dir-pick')));
    await tester.tap(find.byKey(const Key('local-sources-dir-pick')));
    await tester.pumpAndSettle();

    expect(requestedInitialDirectory, p.join(defaultRoot, 'sources'));
    expect(sourcesField.controller!.text, picked);
    expect(find.byKey(const Key('local-sources-dir-reset')), findsOneWidget);

    await tester.tap(find.byKey(const Key('local-sources-dir-reset')));
    await tester.pump();
    expect(sourcesField.controller!.text, p.join(defaultRoot, 'sources'));
  });

  testWidgets('Android 完整版设置弹窗仅显示目录卡片与当前根目录文本并保留旧目录覆盖', (tester) async {
    final temp = await initAppPaths(tester);
    final defaultRoot = p.join(temp.path, 'install', 'userdata', 'olivos');
    final store = _MemorySettingsStore(
      initialLocalSettings: const LocalStorageSettings(
        sourcesDir: r'D:\old\sources',
        instancesDir: r'D:\old\instances',
        runtimeDir: r'D:\old\runtimes',
        cacheDir: r'D:\old\cache',
        sourceChannel: SourceChannel.beta,
        autoCheckUpdates: true,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: _app(androidRuntimeOverride: true),
      ),
    );
    await tester.tap(find.byKey(const Key('open-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('当前根目录：$defaultRoot'), findsOneWidget);
    expect(find.byKey(const Key('local-sources-dir')), findsNothing);
    expect(find.byKey(const Key('local-instances-dir')), findsNothing);
    expect(find.byKey(const Key('local-runtime-dir')), findsNothing);
    expect(find.byKey(const Key('local-cache-dir')), findsNothing);
    for (final suffix in ['pick', 'reset']) {
      expect(find.byKey(Key('local-sources-dir-$suffix')), findsNothing);
      expect(find.byKey(Key('local-instances-dir-$suffix')), findsNothing);
    }

    await tester.ensureVisible(find.text('自动检查版本更新'));
    await tester.tap(find.text('自动检查版本更新'));
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.savedLocalSettings?.sourcesDir, r'D:\old\sources');
    expect(store.savedLocalSettings?.instancesDir, r'D:\old\instances');
    expect(store.savedLocalSettings?.runtimeDir, r'D:\old\runtimes');
    expect(store.savedLocalSettings?.cacheDir, r'D:\old\cache');
    expect(store.savedLocalSettings?.sourceChannel, SourceChannel.beta);
    expect(store.savedLocalSettings?.autoCheckUpdates, isFalse);
  });

  testWidgets('更新渠道支持选择滚动版（main 分支）', (tester) async {
    await initAppPaths(tester);
    final store = _MemorySettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: _app(),
      ),
    );
    await tester.tap(find.byKey(const Key('open-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final channelDropdown = find.byType(DropdownButtonFormField<SourceChannel>);
    await tester.ensureVisible(channelDropdown);
    await tester.tap(channelDropdown);
    await tester.pumpAndSettle();
    expect(find.text('滚动版（main 分支）'), findsWidgets);
    await tester.tap(find.text('滚动版（main 分支）').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.savedLocalSettings?.sourceChannel, SourceChannel.rolling);
  });
}
