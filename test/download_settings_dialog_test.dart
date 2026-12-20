import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/settings/download_settings_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

class _MemorySettingsStore extends SettingsStore {
  _MemorySettingsStore({this.network = const NetworkSettings()});

  NetworkSettings network;
  NetworkSettings? savedNetworkSettings;
  LocalStorageSettings? savedLocalSettings;
  int saveNetworkCount = 0;
  int saveLocalCount = 0;

  @override
  Future<NetworkSettings> loadNetworkSettings() async => network;

  @override
  Future<void> saveNetworkSettings(NetworkSettings settings) async {
    network = settings;
    savedNetworkSettings = settings;
    saveNetworkCount++;
  }

  @override
  Future<LocalStorageSettings> loadLocalStorageSettings() async {
    return const LocalStorageSettings();
  }

  @override
  Future<void> saveLocalStorageSettings(LocalStorageSettings settings) async {
    savedLocalSettings = settings;
    saveLocalCount++;
  }
}

Widget _app({bool? showPythonSection}) {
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
            key: const Key('open-download-settings'),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) =>
                  DownloadSettingsDialog(showPythonSection: showPythonSection),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('open-download-settings')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('下载设置按代理、Python、GitHub 顺序显示三个分组', (tester) async {
    final store = _MemorySettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: _app(showPythonSection: true),
      ),
    );
    await _openDialog(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('下载设置'), findsOneWidget);
    expect(find.text('代理设置'), findsOneWidget);
    expect(find.text('Python 相关下载'), findsOneWidget);
    expect(find.text('GitHub 相关下载'), findsOneWidget);
    expect(find.text('PyPI 镜像站'), findsOneWidget);
    expect(find.text('下载源'), findsOneWidget);
    expect(find.text('代理站'), findsOneWidget);

    final proxyY = tester.getTopLeft(find.text('代理设置')).dy;
    final pythonY = tester.getTopLeft(find.text('Python 相关下载')).dy;
    final githubY = tester.getTopLeft(find.text('GitHub 相关下载')).dy;
    expect(proxyY, lessThan(pythonY));
    expect(pythonY, lessThan(githubY));
  });

  testWidgets('下载设置保存只写入网络设置并保留本地设置不变', (tester) async {
    final store = _MemorySettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: _app(showPythonSection: true),
      ),
    );
    await _openDialog(tester);

    final proxyModeDropdown = find.byType(DropdownButtonFormField<ProxyMode>);
    await tester.ensureVisible(proxyModeDropdown);
    await tester.tap(proxyModeDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('指定代理').last);
    await tester.pumpAndSettle();

    final proxyUrlField = find.byType(TextField).at(0);
    await tester.ensureVisible(proxyUrlField);
    await tester.enterText(proxyUrlField, 'http://127.0.0.1:8080');
    final bypassField = find.byType(TextField).at(1);
    await tester.ensureVisible(bypassField);
    await tester.enterText(bypassField, '127.0.0.1,localhost');

    final fallbackTile = find.text('失败自动回退');
    await tester.ensureVisible(fallbackTile);
    await tester.tap(fallbackTile);
    await tester.pump();

    final firstStation = find.text('GH-Proxy (gh-proxy.com)');
    await tester.ensureVisible(firstStation);
    await tester.tap(firstStation);
    await tester.pump();

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(store.saveNetworkCount, 1);
    expect(store.saveLocalCount, 0);
    expect(store.savedLocalSettings, isNull);
    final saved = store.savedNetworkSettings!;
    expect(saved.proxyMode, ProxyMode.manual);
    expect(saved.proxyUrl, 'http://127.0.0.1:8080');
    expect(saved.proxyBypass, '127.0.0.1,localhost');
    expect(saved.autoFallback, isFalse);
    expect(saved.proxyStations.first.enabled, isFalse);
    expect(saved.pypiIndexUrl, '');
    expect(find.text('下载设置'), findsNothing);
  });

  testWidgets('隐藏 Python 分组时不影响已保存的 PyPI 镜像设置', (tester) async {
    final store = _MemorySettingsStore(
      network: const NetworkSettings(
        pypiIndexUrl: 'https://pypi.tuna.tsinghua.edu.cn/simple',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: _app(showPythonSection: false),
      ),
    );
    await _openDialog(tester);

    expect(find.text('代理设置'), findsOneWidget);
    expect(find.text('Python 相关下载'), findsNothing);
    expect(find.text('PyPI 镜像站'), findsNothing);
    expect(find.text('GitHub 相关下载'), findsOneWidget);

    final fallbackTile = find.text('失败自动回退');
    await tester.ensureVisible(fallbackTile);
    await tester.tap(fallbackTile);
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(store.saveNetworkCount, 1);
    expect(store.saveLocalCount, 0);
    final saved = store.savedNetworkSettings!;
    expect(saved.autoFallback, isFalse);
    expect(saved.pypiIndexUrl, 'https://pypi.tuna.tsinghua.edu.cn/simple');
  });
}
