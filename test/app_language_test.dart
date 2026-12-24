import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/instances/instance_list_page.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/l10n/app_localizations_delegates.dart';
import 'package:olivos_companion/models/app_language.dart';
import 'package:olivos_companion/models/general_settings.dart';
import 'package:olivos_companion/state/instances_provider.dart';
import 'package:olivos_companion/state/language_mode_provider.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

import 'support/memory_instance_store.dart';

class _MemorySettingsStore extends SettingsStore {
  AppLanguage? savedLanguage;

  @override
  Future<GeneralSettings> loadGeneralSettings() async {
    return const GeneralSettings();
  }

  @override
  Future<void> saveAppLanguage(AppLanguage language) async {
    savedLanguage = language;
  }
}

Widget _app(MemoryInstanceStore instances, SettingsStore settings) {
  return ProviderScope(
    overrides: [
      instanceStoreProvider.overrideWithValue(instances),
      settingsStoreProvider.overrideWithValue(settings),
      initialAppLanguageProvider.overrideWithValue(AppLanguage.chinese),
    ],
    child: Consumer(
      builder: (context, ref, child) {
        final language = ref.watch(appLanguageProvider);
        return MaterialApp(
          locale: language.locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localeListResolutionCallback: (locales, supportedLocales) =>
              AppLocalizations.resolveSystemLocale(locales),
          localizationsDelegates: appLocalizationsDelegates,
          theme: buildOlivOSTheme(Brightness.light),
          darkTheme: buildOlivOSTheme(Brightness.dark),
          themeMode: ThemeMode.light,
          home: const InstanceListPage(),
        );
      },
    ),
  );
}

void main() {
  testWidgets('设置子菜单包含通用、语言与本地实例入口', (tester) async {
    final settings = _MemorySettingsStore();
    await tester.pumpWidget(_app(MemoryInstanceStore(), settings));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-submenu')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('general-settings')), findsOneWidget);
    expect(find.byKey(const Key('language-submenu')), findsOneWidget);
    expect(find.byKey(const Key('download-settings')), findsOneWidget);
    expect(find.byKey(const Key('local-settings')), findsOneWidget);
    expect(find.text('通用'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('本地实例'), findsOneWidget);
    expect(find.text('本地实例设置'), findsNothing);
    expect(
      tester.getTopLeft(find.text('通用')).dy,
      lessThan(tester.getTopLeft(find.text('语言')).dy),
    );
    expect(
      tester.getTopLeft(find.text('语言')).dy,
      lessThan(tester.getTopLeft(find.text('下载')).dy),
    );
    expect(
      tester.getTopLeft(find.text('下载')).dy,
      lessThan(tester.getTopLeft(find.text('本地实例')).dy),
    );
  });

  testWidgets('更多菜单的语言选项切换界面语言并持久化', (tester) async {
    final settings = _MemorySettingsStore();
    await tester.pumpWidget(_app(MemoryInstanceStore(), settings));
    await tester.pumpAndSettle();

    expect(find.text('还没有 OlivOS 实例'), findsOneWidget);
    expect(find.text('Witness Union / 见证联合'), findsOneWidget);

    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('language-english')), findsNothing);
    await tester.tap(find.byKey(const Key('settings-submenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('language-submenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('language-english')));
    await tester.pumpAndSettle();

    expect(find.text('No OlivOS instances yet'), findsOneWidget);
    expect(find.text('Add instance'), findsOneWidget);
    expect(find.text('Witness Union / 见证联合'), findsOneWidget);
    expect(settings.savedLanguage, AppLanguage.english);
  });

  testWidgets('语言子菜单列出全部支持的语言并可切换到日语', (tester) async {
    final settings = _MemorySettingsStore();
    await tester.pumpWidget(_app(MemoryInstanceStore(), settings));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('more-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-submenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('language-submenu')));
    await tester.pumpAndSettle();

    for (final option in AppLanguage.values) {
      expect(find.byKey(Key('language-${option.name}')), findsOneWidget);
    }
    for (final label in [
      '简体中文',
      'English',
      '日本語',
      '한국어',
      'Deutsch',
      'Français',
      'Español',
      'Italiano',
      'Português',
      'Русский',
      'Esperanto',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    await tester.tap(find.byKey(const Key('language-japanese')));
    await tester.pumpAndSettle();

    expect(settings.savedLanguage, AppLanguage.japanese);
    expect(find.text('还没有 OlivOS 实例'), findsNothing);
  });
}
