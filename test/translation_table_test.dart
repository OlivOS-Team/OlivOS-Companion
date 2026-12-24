import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/l10n/app_localizations_delegates.dart';
import 'package:olivos_companion/l10n/translations/translations.dart';

void main() {
  const translatedLanguages = [
    'ja',
    'ko',
    'de',
    'fr',
    'es',
    'it',
    'pt',
    'ru',
    'eo',
  ];

  test('翻译表覆盖全部非中英语言且各语言 key 一致', () {
    expect(appTranslations.keys.toSet(), translatedLanguages.toSet());
    final reference = appTranslations['ja']!;
    for (final code in translatedLanguages) {
      final table = appTranslations[code]!;
      expect(table.keys.toSet(), reference.keys.toSet(), reason: code);
      for (final entry in table.entries) {
        expect(entry.value.trim(), isNotEmpty, reason: '$code: ${entry.key}');
      }
    }
    expect(reference.length, greaterThan(400));
  });

  test('界面文案随 locale 变化且不回落为英文', () {
    for (final code in translatedLanguages) {
      final l10n = AppLocalizations(Locale(code));
      expect(l10n.close, isNot('Close'), reason: code);
      expect(l10n.cancel, isNot('Cancel'), reason: code);
      expect(l10n.settings, isNot('Settings'), reason: code);
      expect(l10n.language, isNot('Language'), reason: code);
    }
  });

  test('计数与占位符模板在各语言中正常渲染', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = AppLocalizations(locale);
      expect(l10n.instanceCount(2), contains('2'), reason: locale.toString());
      expect(l10n.selectedCount(3), contains('3'), reason: locale.toString());
      expect(l10n.importConfirm(2), contains('2'), reason: locale.toString());
      expect(
        l10n.exitPromptMessage(1),
        contains('1'),
        reason: locale.toString(),
      );
      expect(
        l10n.fileManagerUploadConflictMessage(2),
        contains('2'),
        reason: locale.toString(),
      );
    }
  });

  test('翻译模板中的花括号成对', () {
    for (final code in translatedLanguages) {
      for (final entry in appTranslations[code]!.entries) {
        var depth = 0;
        for (final char in entry.value.split('')) {
          if (char == '{') depth++;
          if (char == '}') depth--;
          if (depth < 0) fail('$code: ${entry.key} has unbalanced braces');
        }
        if (depth != 0) fail('$code: ${entry.key} has unbalanced braces');
      }
    }
  });

  testWidgets('世界语界面使用自身本地化并在官方缺少翻译时回退英文 Material 文案', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('eo'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: appLocalizationsDelegates,
        home: Builder(
          builder: (context) {
            final l10n = AppLocalizations.of(context);
            final material = MaterialLocalizations.of(context);
            return Column(
              children: [
                Text(l10n.close, key: const Key('eo-close')),
                Text(
                  material.cancelButtonLabel,
                  key: const Key('material-cancel'),
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Close'), findsNothing);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.byKey(const Key('eo-close')), findsOneWidget);
  });
}
