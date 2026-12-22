import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/core/app_paths.dart';
import 'package:olivos_companion/core/app_update_installer.dart';
import 'package:olivos_companion/core/app_update_target.dart';
import 'package:olivos_companion/data/app_release_repository.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/about/app_version.dart';
import 'package:olivos_companion/features/update/app_update_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/app_update_settings.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/state/app_update_provider.dart';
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
  AppUpdateSettings appUpdate = const AppUpdateSettings();
  NetworkSettings network = const NetworkSettings();

  @override
  Future<AppUpdateSettings> loadAppUpdateSettings() async => appUpdate;

  @override
  Future<void> saveAppUpdateSettings(AppUpdateSettings settings) async {
    appUpdate = settings;
  }

  @override
  Future<NetworkSettings> loadNetworkSettings() async => network;

  @override
  Future<void> saveNetworkSettings(NetworkSettings settings) async {
    network = settings;
  }

  @override
  Future<LocalStorageSettings> loadLocalStorageSettings() async {
    return const LocalStorageSettings();
  }
}

class _FakeInstaller extends AppUpdateInstaller {
  _FakeInstaller();

  final openedUrls = <String>[];
  final windowsInstallers = <String>[];
  final apks = <String>[];

  @override
  Future<void> openExternalUrl(String url) async {
    openedUrls.add(url);
  }

  @override
  Future<void> launchWindowsInstaller(String path) async {
    windowsInstallers.add(path);
  }

  @override
  Future<void> installAndroidApk(String path) async {
    apks.add(path);
  }
}

MockClient _releaseClient({
  required List<int> assetBytes,
  required String assetName,
  String? htmlUrl,
  String body = '更新说明内容',
}) {
  final digest = sha256.convert(assetBytes).toString();
  final releaseTag = 'v1.0.0';
  final release = <String, dynamic>{
    'tag_name': releaseTag,
    'prerelease': false,
    'draft': false,
    'name': 'Release 1.0.0',
    'body': body,
    'html_url':
        htmlUrl ??
        'https://github.com/OlivOS-Team/OlivOS-Companion/releases/tag/$releaseTag',
    'published_at': '2026-12-21T00:00:00Z',
    'assets': [
      <String, dynamic>{
        'name': assetName,
        'size': assetBytes.length,
        'digest': 'sha256:$digest',
        'browser_download_url':
            'https://github.com/OlivOS-Team/OlivOS-Companion/releases/download/$releaseTag/$assetName',
      },
    ],
  };
  return MockClient((request) async {
    final url = request.url;
    if (url.host == 'api.github.com' &&
        url.path == '/repos/OlivOS-Team/OlivOS-Companion/releases') {
      return http.Response.bytes(
        utf8.encode(jsonEncode([release])),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    }
    if (url.host == 'github.com' && url.path.endsWith('/$assetName')) {
      return http.Response.bytes(assetBytes, 200);
    }
    return http.Response('not found', 404);
  });
}

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

Widget _dialogHost({
  required _MemorySettingsStore store,
  required AppUpdateTarget target,
  required _FakeInstaller installer,
  required MockClient client,
}) {
  return ProviderScope(
    overrides: [
      settingsStoreProvider.overrideWithValue(store),
      appCurrentVersionProvider.overrideWith(
        (ref) async => const AppVersion(version: '0.9.0', buildNumber: '17'),
      ),
      appUpdateTargetProvider.overrideWithValue(target),
      appReleaseRepositoryProvider.overrideWithValue(
        AppReleaseRepository(client: client, target: target),
      ),
      appUpdateInstallerProvider.overrideWithValue(installer),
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
              key: const Key('open-update-dialog'),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const AppUpdateDialog(),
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
        'olivos-app-update-dialog-',
      );
      await AppPaths.initialize(
        environment: AppPathsEnvironment(
          isWindows: true,
          resolvedExecutable: p.join(dir.path, 'install', 'olivos.exe'),
          environment: const {},
          pathProvider: _FakePathProvider(p.join(dir.path, 'support')),
        ),
      );
      return dir;
    }))!;
    addTearDown(() async => temp.delete(recursive: true));
    return temp;
  }

  testWidgets('Windows 便携版发现新版本时询问并通过外部浏览器打开对应 Release 页面', (tester) async {
    await initAppPaths(tester);
    final store = _MemorySettingsStore();
    final installer = _FakeInstaller();
    const target = AppUpdateTarget(
      type: AppUpdateTargetType.windowsPortable,
      abi: Abi.windowsX64,
    );
    final client = _releaseClient(
      assetBytes: utf8.encode('portable-zip'),
      assetName: 'olivos-companion-1.0.0-windows-portable-x64.zip',
      htmlUrl:
          'https://github.com/OlivOS-Team/OlivOS-Companion/releases/tag/v1.0.0',
    );
    await tester.pumpWidget(
      _dialogHost(
        store: store,
        target: target,
        installer: installer,
        client: client,
      ),
    );
    await tester.tap(find.byKey(const Key('open-update-dialog')));
    await tester.pumpAndSettle();

    expect(find.text('软件更新'), findsOneWidget);
    expect(find.text('当前版本：0.9.0+17'), findsOneWidget);
    expect(find.text('1.0.0'), findsOneWidget);
    expect(find.text('发现新版本 1.0.0'), findsOneWidget);
    expect(find.text('发现新版本 1.0.0，是否下载新版本？'), findsOneWidget);
    expect(
      find.byKey(const Key('app-update-channel-dropdown')),
      findsOneWidget,
    );
    expect(find.text('更新说明'), findsOneWidget);
    expect(find.byKey(const Key('update-open-releases')), findsOneWidget);

    await tester.tap(find.byKey(const Key('update-download-portable')));
    await tester.pumpAndSettle();
    expect(installer.openedUrls, [
      'https://github.com/OlivOS-Team/OlivOS-Companion/releases/tag/v1.0.0',
    ]);

    await tester.tap(find.byKey(const Key('update-open-releases')));
    await tester.pumpAndSettle();
    expect(installer.openedUrls.last, contains('/releases'));
    expect(installer.windowsInstallers, isEmpty);
    expect(installer.apks, isEmpty);
  });

  testWidgets('Windows 安装版下载安装包并校验后打开交互式安装向导', (tester) async {
    final temp = await initAppPaths(tester);
    final store = _MemorySettingsStore();
    final installer = _FakeInstaller();
    const target = AppUpdateTarget(
      type: AppUpdateTargetType.windowsInstaller,
      abi: Abi.windowsX64,
    );
    const assetName = 'olivos-companion-1.0.0-windows-setup-x64.exe';
    final client = _releaseClient(
      assetBytes: utf8.encode('setup-binary'),
      assetName: assetName,
    );
    await tester.pumpWidget(
      _dialogHost(
        store: store,
        target: target,
        installer: installer,
        client: client,
      ),
    );
    await tester.tap(find.byKey(const Key('open-update-dialog')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('update-download-installer')), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-download-installer')));
    await _pumpUntilFound(tester, find.text('安装包已下载并校验完成'));

    expect(find.text('安装包已下载并校验完成'), findsOneWidget);
    expect(find.byKey(const Key('update-open-installer')), findsOneWidget);
    final downloaded = p.join(
      temp.path,
      'support',
      'updates',
      '1.0.0',
      assetName,
    );
    expect(File(downloaded).existsSync(), isTrue);

    await tester.tap(find.byKey(const Key('update-open-installer')));
    await tester.pumpAndSettle();
    expect(installer.windowsInstallers, [downloaded]);
    expect(find.text('已打开安装向导，请按向导提示完成安装'), findsOneWidget);
  });

  testWidgets('Android 远程版只下载自己的 APK 并调用系统安装器', (tester) async {
    await initAppPaths(tester);
    final store = _MemorySettingsStore();
    final installer = _FakeInstaller();
    const target = AppUpdateTarget(
      type: AppUpdateTargetType.androidRemote,
      abi: Abi.androidArm64,
    );
    const assetName = 'olivos-companion-remote-1.0.0-android-arm64-v8a.apk';
    final client = _releaseClient(
      assetBytes: utf8.encode('remote-apk'),
      assetName: assetName,
    );
    await tester.pumpWidget(
      _dialogHost(
        store: store,
        target: target,
        installer: installer,
        client: client,
      ),
    );
    await tester.tap(find.byKey(const Key('open-update-dialog')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('update-download-installer')));
    await _pumpUntilFound(tester, find.byKey(const Key('update-install-apk')));

    expect(find.byKey(const Key('update-install-apk')), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-install-apk')));
    await tester.pumpAndSettle();
    expect(installer.apks, hasLength(1));
    expect(p.basename(installer.apks.single), assetName);
    expect(find.text('已打开系统安装器，请确认安装'), findsOneWidget);
  });

  testWidgets('仅提示平台显示前往 Releases，不显示下载按钮', (tester) async {
    await initAppPaths(tester);
    final store = _MemorySettingsStore();
    final installer = _FakeInstaller();
    const target = AppUpdateTarget(
      type: AppUpdateTargetType.linux,
      abi: Abi.linuxX64,
    );
    final client = _releaseClient(
      assetBytes: utf8.encode('linux'),
      assetName: 'olivos-companion-1.0.0-x86_64.AppImage',
    );
    await tester.pumpWidget(
      _dialogHost(
        store: store,
        target: target,
        installer: installer,
        client: client,
      ),
    );
    await tester.tap(find.byKey(const Key('open-update-dialog')));
    await tester.pumpAndSettle();

    expect(find.text('请前往 GitHub Releases 下载并安装新版本'), findsOneWidget);
    expect(find.byKey(const Key('update-download-installer')), findsNothing);
    expect(find.byKey(const Key('update-download-portable')), findsNothing);
    expect(find.byKey(const Key('update-open-releases')), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-open-releases')));
    await tester.pumpAndSettle();
    expect(installer.openedUrls, [
      'https://github.com/OlivOS-Team/OlivOS-Companion/releases',
    ]);
  });

  testWidgets('更新说明标题加粗并支持 Markdown 与内部滚动', (tester) async {
    await initAppPaths(tester);
    final store = _MemorySettingsStore();
    final installer = _FakeInstaller();
    const target = AppUpdateTarget(
      type: AppUpdateTargetType.windowsPortable,
      abi: Abi.windowsX64,
    );
    final body = [
      '## 新版本亮点',
      '',
      '- 支持 **Markdown** 与 [链接](https://example.com)',
      ...List.generate(30, (index) => '- 列表项 $index'),
    ].join('\n');
    final client = _releaseClient(
      assetBytes: utf8.encode('portable-zip'),
      assetName: 'olivos-companion-1.0.0-windows-portable-x64.zip',
      body: body,
    );
    await tester.pumpWidget(
      _dialogHost(
        store: store,
        target: target,
        installer: installer,
        client: client,
      ),
    );
    await tester.tap(find.byKey(const Key('open-update-dialog')));
    await tester.pumpAndSettle();

    final title = tester.widget<Text>(
      find.byKey(const Key('app-update-release-notes-title')),
    );
    expect(title.style?.fontWeight, FontWeight.bold);
    expect(find.textContaining('新版本亮点'), findsOneWidget);
    expect(find.textContaining('列表项 0'), findsOneWidget);

    final notes = find.byKey(const Key('app-update-release-notes'));
    final scroll = find.byKey(const Key('app-update-release-notes-scroll'));
    expect(notes, findsOneWidget);
    expect(scroll, findsOneWidget);
    expect(tester.getSize(notes).height, lessThanOrEqualTo(300));

    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scroll, matching: find.byType(Scrollable)).first,
    );
    await tester.drag(scroll, const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
  });
}
