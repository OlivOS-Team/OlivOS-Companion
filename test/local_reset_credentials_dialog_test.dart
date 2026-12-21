import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/features/local/local_reset_credentials_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';

Future<String?> _openDialog(WidgetTester tester) async {
  String? result;
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      theme: buildOlivOSTheme(Brightness.light),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              key: const Key('open-reset-dialog'),
              onPressed: () async {
                result = await showDialog<String>(
                  context: context,
                  builder: (_) => const LocalResetCredentialsDialog(),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open-reset-dialog')));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  testWidgets('密码输入对话框默认预填随机密码、默认隐藏、可切换明文与重新生成', (tester) async {
    await _openDialog(tester);
    expect(find.text('重置登录凭证'), findsOneWidget);
    final field = tester.widget<TextField>(
      find.byKey(const Key('local-reset-credentials-password-input')),
    );
    expect(field.obscureText, isTrue);
    final initial = field.controller!.text;
    expect(initial.length, greaterThanOrEqualTo(8));

    await tester.tap(
      find.byKey(const Key('local-reset-credentials-password-visibility')),
    );
    await tester.pump();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const Key('local-reset-credentials-password-input')),
          )
          .obscureText,
      isFalse,
    );

    await tester.tap(
      find.byKey(const Key('local-reset-credentials-regenerate')),
    );
    await tester.pump();
    final regenerated = tester
        .widget<TextField>(
          find.byKey(const Key('local-reset-credentials-password-input')),
        )
        .controller!
        .text;
    expect(regenerated, isNot(initial));
    expect(regenerated.length, greaterThanOrEqualTo(8));
  });

  testWidgets('校验空密码、过短密码和超过 1024 UTF-8 字节的密码', (tester) async {
    await _openDialog(tester);
    final input = find.byKey(
      const Key('local-reset-credentials-password-input'),
    );

    await tester.enterText(input, '');
    await tester.tap(find.byKey(const Key('local-reset-credentials-submit')));
    await tester.pump();
    expect(find.text('密码不能为空'), findsOneWidget);

    await tester.enterText(input, 'short');
    await tester.tap(find.byKey(const Key('local-reset-credentials-submit')));
    await tester.pump();
    expect(find.text('密码至少需要 8 个字符'), findsOneWidget);

    await tester.enterText(input, '密' * 342);
    await tester.tap(find.byKey(const Key('local-reset-credentials-submit')));
    await tester.pump();
    expect(find.text('密码不能超过 1024 个 UTF-8 字节'), findsOneWidget);
    expect(find.text('重置登录凭证'), findsOneWidget);
  });

  testWidgets('合法密码按原样提交并关闭对话框', (tester) async {
    String? result;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: [
          ...GlobalMaterialLocalizations.delegates,
          AppLocalizations.delegate,
        ],
        theme: buildOlivOSTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const Key('open-reset-dialog'),
                onPressed: () async {
                  result = await showDialog<String>(
                    context: context,
                    builder: (_) => const LocalResetCredentialsDialog(),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-reset-dialog')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('local-reset-credentials-password-input')),
      '  custom password  ',
    );
    await tester.tap(find.byKey(const Key('local-reset-credentials-submit')));
    await tester.pumpAndSettle();
    expect(result, '  custom password  ');
    expect(find.text('重置登录凭证'), findsNothing);
  });
}
