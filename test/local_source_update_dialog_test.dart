import 'dart:async';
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

Future<void> _pumpUpdateDialog(
  WidgetTester tester, {
  required InstanceProfile profile,
  required SourceRepository repository,
  SourceVersionCatalog? initialCatalog,
  SourceChannel? initialChannel,
  bool settle = true,
}) async {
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
                  builder: (_) => LocalSourceUpdateDialog(
                    profile: profile,
                    initialCatalog: initialCatalog,
                    initialChannel: initialChannel,
                  ),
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
  if (settle) await tester.pumpAndSettle();
}

const _shaA = '1111111111111111111111111111111111111111';
const _shaB = '2222222222222222222222222222222222222222';

SourceRepository _rollingRepository({
  required String headSha,
  bool failMain = false,
}) {
  return SourceRepository(
    clientProvider: (_) async => MockClient((request) async {
      if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
        if (failMain) return http.Response('not found', 404);
        return http.Response(
          jsonEncode({
            'sha': headSha,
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
}

void main() {
  testWidgets('打开切换版本弹窗并展示包含 beta 的 tag 列表', (tester) async {
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': 'main-sha',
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
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': 'main-sha',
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

  testWidgets('main 同 commit 显示已是最新并禁用更新，修改 Python 后恢复可点击', (tester) async {
    const profile = InstanceProfile(
      id: 'main-1',
      name: 'main',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'main',
        commitSha: _shaA,
        sourceDir: '/sources/main@shaA',
        instanceDir: '/inst',
        port: 20480,
        python: 'managed:3.11',
      ),
    );
    await _pumpUpdateDialog(
      tester,
      profile: profile,
      repository: _rollingRepository(headSha: _shaA),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('当前版本：main（1111111）'), findsOneWidget);
    expect(find.text('当前已是 main 分支最新提交'), findsOneWidget);
    final updateButton = find.widgetWithText(FilledButton, '更新');
    expect(tester.widget<FilledButton>(updateButton).onPressed, isNull);

    final pythonDropdown = find.byKey(
      const Key('local-update-python-dropdown'),
    );
    await tester.ensureVisible(pythonDropdown);
    await tester.tap(pythonDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('托管 Python 3.10').last);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(updateButton).onPressed, isNotNull);
  });

  testWidgets('main 有新提交时展示差异并允许更新', (tester) async {
    const profile = InstanceProfile(
      id: 'main-1',
      name: 'main',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'main',
        commitSha: _shaA,
        sourceDir: '/sources/main@shaA',
        instanceDir: '/inst',
        port: 20480,
      ),
    );
    await _pumpUpdateDialog(
      tester,
      profile: profile,
      repository: _rollingRepository(headSha: _shaB),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('main 分支有新提交：1111111 → 2222222'), findsOneWidget);
    final updateButton = find.widgetWithText(FilledButton, '更新');
    expect(tester.widget<FilledButton>(updateButton).onPressed, isNotNull);
  });

  testWidgets('main 获取失败时保留 tag 列表并显示重试', (tester) async {
    const profile = InstanceProfile(
      id: 'tag-1',
      name: 'tag',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: '/sources/tag',
        instanceDir: '/inst',
        port: 20480,
      ),
    );
    await _pumpUpdateDialog(
      tester,
      profile: profile,
      repository: _rollingRepository(headSha: _shaA, failMain: true),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('获取 main 分支信息失败：'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.textContaining('1.0.8-beta.10'), findsWidgets);
    expect(find.textContaining('main · 滚动'), findsNothing);
  });

  testWidgets('发布成品模式的版本列表不提供 main 滚动项', (tester) async {
    const profile = InstanceProfile(
      id: 'release-1',
      name: 'release',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: '',
        instanceDir: '/inst',
        port: 20480,
        runtimeMode: LocalRuntimeMode.release,
        executablePath: '/inst/runtime/OlivOS',
      ),
    );
    await _pumpUpdateDialog(
      tester,
      profile: profile,
      repository: _rollingRepository(headSha: _shaA),
    );

    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('local-update-tag-dropdown')));
    await tester.pumpAndSettle();
    expect(find.textContaining('main · 滚动'), findsNothing);
    expect(find.text('1.0.8'), findsWidgets);
  });

  testWidgets('传入已获取的版本列表时立即展示并后台静默刷新', (tester) async {
    final pending = Completer<http.Response>();
    final repository = SourceRepository(
      clientProvider: (_) async =>
          MockClient((request) async => pending.future),
    );
    const profile = InstanceProfile(
      id: 'main-1',
      name: 'main',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: 'main',
        commitSha: _shaA,
        sourceDir: '/sources/main@shaA',
        instanceDir: '/inst',
        port: 20480,
      ),
    );
    const initialCatalog = SourceVersionCatalog(
      tags: [SourceTagInfo(name: '1.0.8')],
      rolling: SourceBranchHead(
        branch: 'main',
        commitSha: _shaB,
        treeSha: 'main-tree',
      ),
    );

    await _pumpUpdateDialog(
      tester,
      profile: profile,
      repository: repository,
      initialCatalog: initialCatalog,
      initialChannel: SourceChannel.rolling,
      settle: false,
    );
    await tester.pump();

    expect(find.text('切换版本 - main'), findsOneWidget);
    expect(find.textContaining('main · 滚动（最新 2222222）'), findsOneWidget);
    expect(find.text('正在获取版本列表…'), findsNothing);

    pending.complete(http.Response('[]', 500));
    await tester.pumpAndSettle();
    expect(find.textContaining('main · 滚动（最新 2222222）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('版本列表加载超时后显示错误并可重试', (tester) async {
    final pending = Completer<http.Response>();
    var hang = true;
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (hang) return pending.future;
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': _shaB,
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
    const profile = InstanceProfile(
      id: 'tag-1',
      name: 'tag',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: '/sources/tag',
        instanceDir: '/inst',
        port: 20480,
      ),
    );

    await _pumpUpdateDialog(
      tester,
      profile: profile,
      repository: repository,
      settle: false,
    );
    expect(find.text('正在获取版本列表…'), findsOneWidget);

    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    expect(find.text('获取版本列表超时，请检查网络后重试。'), findsOneWidget);
    final retry = find.byKey(const Key('local-update-load-retry'));
    expect(retry, findsOneWidget);

    hang = false;
    pending.complete(http.Response('[]', 500));
    await tester.tap(retry);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('获取版本列表超时'), findsNothing);
    expect(find.text('1.0.8'), findsWidgets);
  });

  testWidgets('PyPy 实例打开切换弹窗时显示 PyPy 运行时与唯一版本并可切回 CPython', (tester) async {
    const profile = InstanceProfile(
      id: 'pypy-1',
      name: 'pypy',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8',
        sourceDir: '/sources/1.0.8',
        instanceDir: '/inst',
        port: 20480,
        python: 'pypy:7.3.23',
      ),
    );
    await _pumpUpdateDialog(
      tester,
      profile: profile,
      repository: _rollingRepository(headSha: _shaA),
    );

    expect(tester.takeException(), isNull);
    final runtimeDropdown = find.byKey(
      const Key('local-update-python-runtime-dropdown'),
    );
    expect(runtimeDropdown, findsOneWidget);
    expect(
      find.descendant(of: runtimeDropdown, matching: find.text('PyPy')),
      findsOneWidget,
    );
    final versionDropdown = find.byKey(
      const Key('local-update-python-dropdown'),
    );
    expect(
      find.descendant(
        of: versionDropdown,
        matching: find.text('托管 PyPy 7.3.23（实验性）'),
      ),
      findsOneWidget,
    );
    final updateButton = find.widgetWithText(FilledButton, '更新');
    expect(tester.widget<FilledButton>(updateButton).onPressed, isNotNull);

    await tester.ensureVisible(runtimeDropdown);
    await tester.tap(runtimeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('CPython').last);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: versionDropdown,
        matching: find.text('托管 Python 3.11'),
      ),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(updateButton).onPressed, isNotNull);
  });
}
