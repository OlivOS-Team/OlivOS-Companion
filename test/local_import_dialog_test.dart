import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/core/app_paths.dart';
import 'package:olivos_companion/data/local_data_archive.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/features/local/local_import_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/state/directory_picker_provider.dart';
import 'package:olivos_companion/state/instances_provider.dart';
import 'package:olivos_companion/state/local_instances_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/memory_instance_store.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.supportPath);

  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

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

class _FakeImportService extends LocalInstanceService {
  final calls =
      <
        ({
          String archivePath,
          String? instanceId,
          String? name,
          String? tag,
          String? pythonSelection,
          LocalRuntimeMode? runtimeMode,
          int? port,
          String? instanceDir,
        })
      >[];

  @override
  Future<LocalInstanceCreation> importInstanceData({
    required String archivePath,
    String? instanceId,
    String? name,
    String? tag,
    String? pythonSelection,
    LocalRuntimeMode? runtimeMode,
    int? port,
    String? instanceDir,
    LocalDeploymentProgressCallback? onProgress,
    LocalOperationCancellation? cancellation,
  }) async {
    calls.add((
      archivePath: archivePath,
      instanceId: instanceId,
      name: name,
      tag: tag,
      pythonSelection: pythonSelection,
      runtimeMode: runtimeMode,
      port: port,
      instanceDir: instanceDir,
    ));
    final tracker = LocalDeploymentProgressTracker(
      steps: const [
        LocalDeploymentStep.importData,
        LocalDeploymentStep.downloadSource,
      ],
      onProgress: onProgress ?? (_) {},
    );
    tracker.start(LocalDeploymentStep.importData, progress: 0.5);
    tracker.complete(LocalDeploymentStep.importData);
    tracker.start(LocalDeploymentStep.downloadSource, progress: 0.5);
    tracker.complete(LocalDeploymentStep.downloadSource);
    final chosenPort = port ?? 20480;
    final chosenDir = instanceDir ?? '/inst';
    return LocalInstanceCreation(
      profile: InstanceProfile(
        id: instanceId ?? 'generated',
        name: name?.trim().isNotEmpty == true ? name!.trim() : '导入实例',
        baseUrl: 'http://127.0.0.1:$chosenPort',
        kind: InstanceKind.local,
        local: LocalInstanceConfig(
          tag: tag ?? '1.0.8-beta.10',
          sourceDir: runtimeMode == LocalRuntimeMode.release ? '' : '/src',
          instanceDir: chosenDir,
          port: chosenPort,
          runtimeMode: runtimeMode ?? LocalRuntimeMode.source,
          executablePath: runtimeMode == LocalRuntimeMode.release
              ? p.join(chosenDir, 'runtime', 'OlivOS.exe')
              : null,
        ),
      ),
      password: 'imported-password',
    );
  }
}

LocalInstanceArchiveInfo _info({
  String tag = '1.0.8-beta.10',
  String? commitSha,
  LocalRuntimeMode mode = LocalRuntimeMode.source,
  String? instanceName = '备份实例',
}) {
  return LocalInstanceArchiveInfo(
    archivePath: p.join('tmp', 'backup.zip'),
    manifest: LocalInstanceArchiveManifest(
      format: localInstanceArchiveFormat,
      version: 1,
      createdAt: DateTime.utc(2026, 12, 21),
      instanceName: instanceName,
      tag: tag,
      commitSha: commitSha,
      runtimeMode: mode,
      includedRoots: const ['conf', 'plugin', 'data'],
      excludedPaths: const [],
      appVersion: '0.9.0',
    ),
    fileCount: 3,
    totalBytes: 2048,
    skippedCount: 0,
    files: const ['conf/config.json'],
  );
}

Widget _app({
  required LocalInstanceArchiveInfo info,
  required _MemorySettingsStore settingsStore,
  required SourceRepository sourceRepository,
  required MemoryInstanceStore instanceStore,
  required _FakeImportService service,
  String? Function(String? initialDirectory)? picker,
  bool? androidRuntimeOverride,
}) {
  return ProviderScope(
    overrides: [
      settingsStoreProvider.overrideWithValue(settingsStore),
      sourceRepositoryProvider.overrideWithValue(sourceRepository),
      instanceStoreProvider.overrideWithValue(instanceStore),
      localInstanceServiceProvider.overrideWithValue(service),
      if (picker != null)
        directoryPickerProvider.overrideWithValue(({
          String? initialDirectory,
        }) async {
          return picker(initialDirectory);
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
              key: const Key('open-import'),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => LocalInstanceImportDialog(
                  archivePath: info.archivePath,
                  info: info,
                  androidRuntimeOverride: androidRuntimeOverride,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  late PathProviderPlatform originalPathProvider;
  late Directory temp;

  setUp(() async {
    originalPathProvider = PathProviderPlatform.instance;
    AppPaths.resetForTesting();
    temp = await Directory.systemTemp.createTemp('olivos-import-dialog-');
    await AppPaths.initialize(
      environment: AppPathsEnvironment(
        isWindows: true,
        resolvedExecutable: p.join(
          temp.path,
          'install',
          'olivos_companion.exe',
        ),
        environment: const {},
        pathProvider: _FakePathProvider(p.join(temp.path, 'support')),
      ),
    );
  });

  tearDown(() async {
    PathProviderPlatform.instance = originalPathProvider;
    AppPaths.resetForTesting();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  SourceRepository tagsRepository(List<String> tags) {
    return SourceRepository(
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
            for (final tag in tags)
              {
                'name': tag,
                'commit': {'sha': 'sha-$tag'},
              },
          ]),
          200,
        );
      }),
    );
  }

  testWidgets('展示数据包摘要与清单默认值，确认后导入并保存实例', (tester) async {
    final service = _FakeImportService();
    final instanceStore = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        info: _info(),
        settingsStore: _MemorySettingsStore(),
        sourceRepository: tagsRepository(['1.0.8-beta.10', '1.0.8']),
        instanceStore: instanceStore,
        service: service,
      ),
    );
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('从数据包导入'), findsOneWidget);
    expect(find.textContaining('3 个文件'), findsOneWidget);
    expect(find.textContaining('2 KB'), findsOneWidget);
    expect(find.textContaining('生成新的实例密码'), findsOneWidget);
    final nameField = tester.widget<TextField>(
      find.byKey(const Key('local-import-name')),
    );
    expect(nameField.controller!.text, '备份实例');
    expect(find.byKey(const Key('local-import-tag-dropdown')), findsOneWidget);
    final modeDropdown = find.byKey(
      const Key('local-import-runtime-mode-dropdown'),
    );
    expect(modeDropdown, findsOneWidget);
    expect(
      find.descendant(of: modeDropdown, matching: find.text('源码')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('local-python-dropdown')), findsNothing);

    final dirField = tester.widget<TextField>(
      find.byKey(const Key('local-import-instance-dir')),
    );
    final defaultDir = dirField.controller!.text;
    expect(defaultDir, isNotEmpty);
    expect(
      p.dirname(defaultDir),
      p.join(temp.path, 'install', 'userdata', 'olivos', 'instances'),
    );

    await tester.enterText(find.byKey(const Key('local-import-name')), '新实例');
    await tester.enterText(find.byKey(const Key('local-import-port')), '20501');
    await tester.tap(find.byKey(const Key('local-import-confirm')));
    await tester.pumpAndSettle();

    expect(service.calls, hasLength(1));
    final call = service.calls.single;
    expect(call.archivePath, p.join('tmp', 'backup.zip'));
    expect(call.instanceId, isNotEmpty);
    expect(call.name, '新实例');
    expect(call.tag, '1.0.8-beta.10');
    expect(call.runtimeMode, LocalRuntimeMode.source);
    expect(call.port, 20501);
    expect(call.instanceDir, defaultDir);
    expect(instanceStore.profiles, hasLength(1));
    expect(instanceStore.profiles.single.name, '新实例');
    expect(
      instanceStore.passwords[instanceStore.profiles.single.id],
      'imported-password',
    );
    expect(find.text('从数据包导入'), findsNothing);
  });

  testWidgets('发布成品清单预选发布成品并隐藏运行方式以外的 Python 控件；清单 tag 不可用时提示', (tester) async {
    final service = _FakeImportService();
    final instanceStore = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        info: _info(mode: LocalRuntimeMode.release, tag: '9.9.9'),
        settingsStore: _MemorySettingsStore(),
        sourceRepository: tagsRepository(['1.0.8']),
        instanceStore: instanceStore,
        service: service,
      ),
    );
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pump();
    await tester.pumpAndSettle();

    final modeDropdown = find.byKey(
      const Key('local-import-runtime-mode-dropdown'),
    );
    expect(modeDropdown, findsOneWidget);
    expect(
      find.descendant(of: modeDropdown, matching: find.text('发布成品（CLI）')),
      findsOneWidget,
    );
    expect(
      find.textContaining('使用所选版本的 GitHub Release CLI 成品'),
      findsOneWidget,
    );
    expect(find.text('清单中的版本当前不可用，请重新选择。'), findsOneWidget);
    expect(find.text('从数据包导入'), findsOneWidget);

    await tester.tap(find.byKey(const Key('local-import-confirm')));
    await tester.pumpAndSettle();
    expect(service.calls, hasLength(1));
    expect(service.calls.single.tag, '1.0.8');
    expect(service.calls.single.runtimeMode, LocalRuntimeMode.release);
  });

  testWidgets('目标目录非空时拒绝导入并可恢复默认目录', (tester) async {
    final service = _FakeImportService();
    final instanceStore = MemoryInstanceStore();
    final nonEmpty = Directory(p.join(temp.path, 'non-empty'));
    nonEmpty.createSync(recursive: true);
    File(p.join(nonEmpty.path, 'existing.txt')).writeAsStringSync('x');
    await tester.pumpWidget(
      _app(
        info: _info(),
        settingsStore: _MemorySettingsStore(),
        sourceRepository: tagsRepository(['1.0.8-beta.10']),
        instanceStore: instanceStore,
        service: service,
        picker: (_) => nonEmpty.path,
      ),
    );
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pump();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('local-import-instance-dir-pick')));
    await tester.pumpAndSettle();
    expect(find.text('目标实例目录不是空目录，请选择新的空目录或恢复默认目录。'), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-import-confirm')));
    await tester.pumpAndSettle();
    expect(service.calls, isEmpty);
    expect(instanceStore.profiles, isEmpty);

    await tester.tap(find.byKey(const Key('local-import-instance-dir-reset')));
    await tester.pumpAndSettle();
    expect(find.text('目标实例目录不是空目录，请选择新的空目录或恢复默认目录。'), findsNothing);
    await tester.tap(find.byKey(const Key('local-import-confirm')));
    await tester.pumpAndSettle();
    expect(service.calls, hasLength(1));
    expect(instanceStore.profiles, hasLength(1));
  });

  testWidgets('Android 完整版导入对话框目录字段只读且无选择或重置按钮', (tester) async {
    final service = _FakeImportService();
    final instanceStore = MemoryInstanceStore();
    var pickerCalls = 0;
    await tester.pumpWidget(
      _app(
        info: _info(),
        settingsStore: _MemorySettingsStore(),
        sourceRepository: tagsRepository(['1.0.8-beta.10']),
        instanceStore: instanceStore,
        service: service,
        androidRuntimeOverride: true,
        picker: (_) {
          pickerCalls++;
          return p.join(temp.path, 'picked');
        },
      ),
    );
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pump();
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.byKey(const Key('local-import-instance-dir')),
    );
    expect(field.readOnly, isTrue);
    expect(field.onTap, isNull);
    expect(
      p.dirname(field.controller!.text),
      p.join(temp.path, 'install', 'userdata', 'olivos', 'instances'),
    );
    expect(
      find.byKey(const Key('local-import-instance-dir-pick')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('local-import-instance-dir-reset')),
      findsNothing,
    );
    await tester.tap(find.byKey(const Key('local-import-instance-dir')));
    await tester.pump();
    expect(pickerCalls, 0);
    expect(
      find.byKey(const Key('local-import-runtime-mode-dropdown')),
      findsNothing,
    );
    expect(find.textContaining('Android 完整版使用应用内置的 Python'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('local-import-name')),
      'Android 导入',
    );
    await tester.tap(find.byKey(const Key('local-import-confirm')));
    await tester.pumpAndSettle();
    expect(service.calls, hasLength(1));
    expect(service.calls.single.instanceDir, field.controller!.text);
  });

  testWidgets('main 数据包默认固定导出 commit 并同时提供 latest 选项', (tester) async {
    const shaA = '1111111111111111111111111111111111111111';
    const shaB = '2222222222222222222222222222222222222222';
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': shaB,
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
    final service = _FakeImportService();
    final instanceStore = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        info: _info(tag: 'main', commitSha: shaA),
        settingsStore: _MemorySettingsStore(),
        sourceRepository: repository,
        instanceStore: instanceStore,
        service: service,
      ),
    );
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('main · 滚动（导出时 1111111）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-import-tag-dropdown')));
    await tester.pumpAndSettle();
    expect(find.text('main · 滚动（最新 2222222）'), findsOneWidget);
    expect(find.text('main · 滚动（导出时 1111111）'), findsWidgets);
    await tester.tap(find.text('main · 滚动（导出时 1111111）').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('local-import-confirm')));
    await tester.pumpAndSettle();
    expect(service.calls, hasLength(1));
    expect(service.calls.single.tag, 'main@$shaA');
  });

  testWidgets('main 数据包不带 commitSha 时回退 latest main', (tester) async {
    const shaB = '2222222222222222222222222222222222222222';
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response(
            jsonEncode({
              'sha': shaB,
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
    final service = _FakeImportService();
    final instanceStore = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        info: _info(tag: 'main'),
        settingsStore: _MemorySettingsStore(),
        sourceRepository: repository,
        instanceStore: instanceStore,
        service: service,
      ),
    );
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('main · 滚动（最新 2222222）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-import-confirm')));
    await tester.pumpAndSettle();
    expect(service.calls, hasLength(1));
    expect(service.calls.single.tag, 'main');
  });

  testWidgets('main 获取失败时 manifest 标记不可用并保留重试', (tester) async {
    final repository = SourceRepository(
      clientProvider: (_) async => MockClient((request) async {
        if (request.url.path == '/repos/OlivOS-Team/OlivOS/commits/main') {
          return http.Response('not found', 404);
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
    final service = _FakeImportService();
    final instanceStore = MemoryInstanceStore();
    await tester.pumpWidget(
      _app(
        info: _info(tag: 'main'),
        settingsStore: _MemorySettingsStore(),
        sourceRepository: repository,
        instanceStore: instanceStore,
        service: service,
      ),
    );
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('获取 main 分支信息失败：'), findsOneWidget);
    expect(find.text('清单中的版本当前不可用，请重新选择。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });
}
