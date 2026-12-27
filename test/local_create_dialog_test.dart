import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/core/app_paths.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/features/local/local_dialogs.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/state/directory_picker_provider.dart';
import 'package:olivos_companion/state/local_instances_provider.dart';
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
  _MemorySettingsStore({this.localSettings = const LocalStorageSettings()});

  final LocalStorageSettings localSettings;

  @override
  Future<LocalStorageSettings> loadLocalStorageSettings() async {
    return localSettings;
  }

  @override
  Future<NetworkSettings> loadNetworkSettings() async {
    return const NetworkSettings();
  }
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

  testWidgets('创建本地实例显示默认数据目录并支持目录选择器', (tester) async {
    final temp = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(
        'olivos-create-dialog-test-',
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
    final defaultRoot = p.join(temp.path, 'install', 'userdata', 'olivos');
    final picked = p.join(temp.path, 'picked-instance');
    Directory(p.join(picked, 'data', 'conf')).createSync(recursive: true);
    File(p.join(picked, 'data', 'conf', 'webui_auth.json'))
        .writeAsStringSync('{}');
    String? requestedInitialDirectory;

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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          sourceRepositoryProvider.overrideWithValue(repository),
          directoryPickerProvider.overrideWithValue(({
            String? initialDirectory,
          }) async {
            requestedInitialDirectory = initialDirectory;
            return picked;
          }),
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
                  key: const Key('open-create'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const LocalInstanceCreateDialog(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-create')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final field = tester.widget<TextField>(
      find.byKey(const Key('local-instance-dir')),
    );
    final defaultDir = field.controller!.text;
    expect(field.readOnly, isTrue);
    expect(p.dirname(defaultDir), p.join(defaultRoot, 'instances'));
    expect(p.basename(defaultDir), isNotEmpty);

    final pythonDropdown = find.byKey(const Key('local-python-dropdown'));
    await tester.ensureVisible(pythonDropdown);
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
    await tester.tap(find.text('托管 Python 3.11').last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const Key('local-instance-dir-pick')),
    );
    await tester.tap(find.byKey(const Key('local-instance-dir-pick')));
    await tester.pumpAndSettle();

    expect(requestedInitialDirectory, defaultDir);
    expect(field.controller!.text, picked);
    expect(find.text('检测到已有实例数据，启动时将重置 WebUI 密码'), findsOneWidget);
    expect(find.byKey(const Key('local-instance-dir-reset')), findsOneWidget);

    await tester.tap(find.byKey(const Key('local-instance-dir-reset')));
    await tester.pump();
    expect(field.controller!.text, defaultDir);
    expect(find.text('检测到已有实例数据，启动时将重置 WebUI 密码'), findsNothing);

    final modeDropdown = find.byKey(const Key('local-runtime-mode-dropdown'));
    expect(modeDropdown, findsOneWidget);
    expect(
      find.descendant(of: modeDropdown, matching: find.text('源码')),
      findsOneWidget,
    );
    await tester.ensureVisible(modeDropdown);
    await tester.tap(modeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('发布成品（CLI）').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('local-python-dropdown')), findsNothing);
    expect(find.text('使用系统 Python'), findsNothing);
    expect(find.textContaining('无需下载源码或配置 Python'), findsOneWidget);
    expect(
      find.textContaining('使用所选版本的 GitHub Release CLI 成品'),
      findsOneWidget,
    );

    await tester.ensureVisible(modeDropdown);
    await tester.tap(modeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('源码').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local-python-dropdown')), findsOneWidget);
    final runtimeDropdown = find.byKey(
      const Key('local-python-runtime-dropdown'),
    );
    expect(runtimeDropdown, findsOneWidget);
    expect(
      tester.getTopLeft(runtimeDropdown).dy,
      greaterThan(tester.getTopLeft(modeDropdown).dy),
    );
    expect(
      tester.getTopLeft(runtimeDropdown).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const Key('local-python-dropdown'))).dy,
      ),
    );
    await tester.ensureVisible(runtimeDropdown);
    await tester.tap(runtimeDropdown);
    await tester.pumpAndSettle();
    expect(find.text('CPython'), findsWidgets);
    expect(find.text('PyPy'), findsWidgets);
    await tester.tap(find.text('PyPy').last);
    await tester.pumpAndSettle();
    expect(find.text('托管 PyPy 7.3.23（实验性）'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('local-python-dropdown')));
    await tester.tap(find.byKey(const Key('local-python-dropdown')));
    await tester.pumpAndSettle();
    expect(find.text('托管 PyPy 7.3.23（实验性）'), findsWidgets);
    expect(find.text('托管 Python 3.11'), findsNothing);
    await tester.tap(find.text('托管 PyPy 7.3.23（实验性）').last);
    await tester.pumpAndSettle();
  });

  testWidgets('Android 完整版创建对话框目录字段只读且无选择或重置按钮', (tester) async {
    AppPaths.resetForTesting();
    final temp = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(
        'olivos-create-android-test-',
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
    addTearDown(() async {
      AppPaths.resetForTesting();
      await temp.delete(recursive: true);
    });
    final defaultRoot = p.join(temp.path, 'install', 'userdata', 'olivos');
    var pickerCalls = 0;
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
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          sourceRepositoryProvider.overrideWithValue(repository),
          directoryPickerProvider.overrideWithValue(({
            String? initialDirectory,
          }) async {
            pickerCalls++;
            return p.join(temp.path, 'picked');
          }),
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
                  key: const Key('open-create'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const LocalInstanceCreateDialog(
                      androidRuntimeOverride: true,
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
    await tester.tap(find.byKey(const Key('open-create')));
    await tester.pump();
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.byKey(const Key('local-instance-dir')),
    );
    expect(field.readOnly, isTrue);
    expect(field.onTap, isNull);
    expect(p.dirname(field.controller!.text), p.join(defaultRoot, 'instances'));
    expect(find.byKey(const Key('local-instance-dir-pick')), findsNothing);
    expect(find.byKey(const Key('local-instance-dir-reset')), findsNothing);
    await tester.tap(find.byKey(const Key('local-instance-dir')));
    await tester.pump();
    expect(pickerCalls, 0);
    expect(find.byKey(const Key('local-runtime-mode-dropdown')), findsNothing);
    expect(find.byKey(const Key('local-python-dropdown')), findsNothing);
    expect(
      find.byKey(const Key('local-python-runtime-dropdown')),
      findsNothing,
    );
    expect(find.textContaining('Android 完整版使用应用内置的 Python'), findsOneWidget);
  });

  testWidgets('滚动渠道默认选中 main 并在发布成品模式回退 tag', (tester) async {
    const mainSha = '2222222222222222222222222222222222222222';
    final temp = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(
        'olivos-create-rolling-',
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
    addTearDown(() async {
      AppPaths.resetForTesting();
      await temp.delete(recursive: true);
    });
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': mainSha,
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
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(
            _MemorySettingsStore(
              localSettings: const LocalStorageSettings(
                sourceChannel: SourceChannel.rolling,
              ),
            ),
          ),
          sourceRepositoryProvider.overrideWithValue(repository),
          directoryPickerProvider.overrideWithValue(({
            String? initialDirectory,
          }) async {
            return null;
          }),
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
                  key: const Key('open-create'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const LocalInstanceCreateDialog(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-create')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('main · 滚动（最新 2222222）'), findsOneWidget);
    expect(find.text('main 分支为滚动版本，将拉取最新提交；稳定性可能低于正式版本。'), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-create-tag-dropdown')));
    await tester.pumpAndSettle();
    expect(find.text('main · 滚动（最新 2222222）'), findsWidgets);
    await tester.tap(find.text('1.0.8').last);
    await tester.pumpAndSettle();

    final modeDropdown = find.byKey(const Key('local-runtime-mode-dropdown'));
    await tester.ensureVisible(modeDropdown);
    await tester.tap(modeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('发布成品（CLI）').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('main · 滚动'), findsNothing);
  });
}
