import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/settings/general_settings_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/app_update_settings.dart';
import 'package:olivos_companion/models/general_settings.dart';
import 'package:olivos_companion/state/general_settings_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

class _MemorySettingsStore extends SettingsStore {
  GeneralSettings? savedGeneralSettings;
  AppUpdateSettings? savedAppUpdateSettings;

  @override
  Future<GeneralSettings> loadGeneralSettings() async {
    return const GeneralSettings(launchAtStartup: false);
  }

  @override
  Future<void> saveGeneralSettings(GeneralSettings settings) async {
    savedGeneralSettings = settings;
  }

  @override
  Future<AppUpdateSettings> loadAppUpdateSettings() async {
    return const AppUpdateSettings();
  }

  @override
  Future<void> saveAppUpdateSettings(AppUpdateSettings settings) async {
    savedAppUpdateSettings = settings;
  }
}

void main() {
  testWidgets('通用设置可切换并保存开机自启动与显示实例地址', (tester) async {
    final store = _MemorySettingsStore();
    final autostartCalls = <bool>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          autostartSetterProvider.overrideWithValue((enabled) async {
            autostartCalls.add(enabled);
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
                  key: const Key('open-general-settings'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const GeneralSettingsDialog(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-general-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.text('通用设置'), findsOneWidget);
    expect(find.text('开机自启动'), findsOneWidget);
    expect(find.text('随系统登录自动启动 OlivOS 托盘'), findsOneWidget);
    expect(find.text('显示实例地址'), findsOneWidget);
    expect(find.text('在主页的实例卡片上显示 WebUI 地址'), findsOneWidget);
    expect(find.text('关闭行为'), findsOneWidget);
    expect(find.text('关闭最后一个窗口时询问'), findsOneWidget);
    expect(find.text('不询问时的操作'), findsOneWidget);
    expect(find.text('启动时自动检查软件更新'), findsOneWidget);

    await tester.tap(find.text('开机自启动'));
    await tester.pump();
    await tester.ensureVisible(find.text('显示实例地址'));
    await tester.tap(find.text('显示实例地址'));
    await tester.pump();
    await tester.ensureVisible(find.text('关闭最后一个窗口时询问'));
    await tester.tap(find.text('关闭最后一个窗口时询问'));
    await tester.pump();
    await tester.ensureVisible(find.text('启动时自动检查软件更新'));
    await tester.tap(find.text('启动时自动检查软件更新'));
    await tester.pump();
    final actionDropdown = find.byKey(
      const Key('close-last-window-action-dropdown'),
    );
    await tester.ensureVisible(actionDropdown);
    await tester.tap(actionDropdown);
    await tester.pumpAndSettle();
    expect(find.text('最小化到托盘'), findsWidgets);
    expect(find.text('退出 OlivOS'), findsWidgets);
    await tester.tap(find.text('退出 OlivOS').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(store.savedGeneralSettings?.launchAtStartup, isTrue);
    expect(store.savedGeneralSettings?.showInstanceAddress, isTrue);
    expect(store.savedGeneralSettings?.askOnLastWindowClose, isFalse);
    expect(
      store.savedGeneralSettings?.closeLastWindowAction,
      CloseLastWindowAction.exit,
    );
    expect(store.savedAppUpdateSettings?.autoCheckOnStartup, isFalse);
    expect(store.savedAppUpdateSettings?.channel, AppUpdateChannel.stable);
    expect(autostartCalls, [true]);
    expect(find.text('通用设置'), findsNothing);
  });
}
