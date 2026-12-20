import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/settings/general_settings_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/general_settings.dart';
import 'package:olivos_companion/state/general_settings_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

class _MemorySettingsStore extends SettingsStore {
  GeneralSettings? savedGeneralSettings;

  @override
  Future<GeneralSettings> loadGeneralSettings() async {
    return const GeneralSettings(launchAtStartup: false);
  }

  @override
  Future<void> saveGeneralSettings(GeneralSettings settings) async {
    savedGeneralSettings = settings;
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

    await tester.tap(find.text('开机自启动'));
    await tester.pump();
    await tester.ensureVisible(find.text('显示实例地址'));
    await tester.tap(find.text('显示实例地址'));
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(store.savedGeneralSettings?.launchAtStartup, isTrue);
    expect(store.savedGeneralSettings?.showInstanceAddress, isFalse);
    expect(autostartCalls, [true]);
    expect(find.text('通用设置'), findsNothing);
  });
}
