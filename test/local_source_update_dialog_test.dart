import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/features/local/local_source_update_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/state/local_instances_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

class _MemorySettingsStore extends SettingsStore {
  @override
  Future<LocalStorageSettings> loadLocalStorageSettings() async {
    return const LocalStorageSettings();
  }

  @override
  Future<NetworkSettings> loadNetworkSettings() async {
    return const NetworkSettings();
  }
}

void main() {
  testWidgets('打开切换版本弹窗并展示包含 beta 的 tag 列表', (tester) async {
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        return http.Response(
          jsonEncode([
            {
              'name': '1.0.8-beta.10',
              'commit': {'sha': 'a'},
            },
            {
              'name': '1.0.8',
              'commit': {'sha': 'b'},
            },
          ]),
          200,
        );
      }),
    );
    const profile = InstanceProfile(
      id: 'local-1',
      name: 'test',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '/src',
        instanceDir: '/inst',
        port: 20480,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          sourceRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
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
                  key: const Key('open-source-update'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) =>
                        const LocalSourceUpdateDialog(profile: profile),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('open-source-update')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('1.0.8-beta.10'), findsWidgets);
    expect(find.text('1.0.8'), findsWidgets);
    expect(find.text('列表同时包含正式版与测试版（beta）tag，可自由选择。'), findsNothing);

    await tester.tap(find.byKey(const Key('local-update-tag-dropdown')));
    await tester.pumpAndSettle();
    expect(find.textContaining('测试版'), findsOneWidget);
    await tester.tap(find.textContaining('测试版'));
    await tester.pumpAndSettle();

    final pythonDropdown = find.byKey(
      const Key('local-update-python-dropdown'),
    );
    expect(pythonDropdown, findsOneWidget);
    expect(
      find.descendant(
        of: pythonDropdown,
        matching: find.text('托管 Python 3.11'),
      ),
      findsOneWidget,
    );

    await tester.tap(pythonDropdown);
    await tester.pumpAndSettle();
    for (final version in ['3.10', '3.11', '3.12', '3.13', '3.14', '3.15']) {
      expect(find.text('托管 Python $version'), findsWidgets);
    }
    await tester.tap(find.text('托管 Python 3.10').last);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: pythonDropdown,
        matching: find.text('托管 Python 3.10'),
      ),
      findsOneWidget,
    );

    final modeDropdown = find.byKey(
      const Key('local-update-runtime-mode-dropdown'),
    );
    expect(modeDropdown, findsOneWidget);
    await tester.ensureVisible(modeDropdown);
    await tester.tap(modeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('发布成品（CLI）').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('local-update-python-dropdown')), findsNothing);
    expect(find.text('使用系统 Python'), findsNothing);
    expect(find.text('切换运行方式会下载并校验目标版本对应的运行文件，实例数据保持不变。'), findsOneWidget);
    expect(
      find.textContaining('使用所选版本的 GitHub Release CLI 成品'),
      findsOneWidget,
    );
  });

  testWidgets('发布成品实例打开版本切换弹窗时隐藏 Python 配置', (tester) async {
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        return http.Response(
          jsonEncode([
            {
              'name': '1.0.8-beta.10',
              'commit': {'sha': 'a'},
            },
          ]),
          200,
        );
      }),
    );
    const profile = InstanceProfile(
      id: 'release-1',
      name: 'test',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '',
        instanceDir: '/inst',
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: '/inst/runtime/OlivOS',
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          sourceRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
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
                  key: const Key('open-source-update'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) =>
                        const LocalSourceUpdateDialog(profile: profile),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('open-source-update')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final modeDropdown = find.byKey(
      const Key('local-update-runtime-mode-dropdown'),
    );
    expect(modeDropdown, findsOneWidget);
    expect(
      find.descendant(of: modeDropdown, matching: find.text('发布成品（CLI）')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('local-update-python-dropdown')), findsNothing);
    expect(find.text('选择新版本将重新下载并校验 CLI 发布成品，实例数据保持不变。'), findsOneWidget);
    expect(
      find.textContaining('使用所选版本的 GitHub Release CLI 成品'),
      findsOneWidget,
    );

    await tester.ensureVisible(modeDropdown);
    await tester.tap(modeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('源码').last);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('local-update-python-dropdown')),
      findsOneWidget,
    );
    expect(find.text('切换运行方式会下载并校验目标版本对应的运行文件，实例数据保持不变。'), findsOneWidget);
  });
}
