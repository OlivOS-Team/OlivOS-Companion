import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/general_settings.dart';
import 'package:olivos_companion/widgets/last_window_close_dialog.dart';

Widget _host(void Function(Future<LastWindowCloseResult?>) onOpen) {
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
            key: const Key('open-close-dialog'),
            onPressed: () {
              onOpen(
                showDialog<LastWindowCloseResult>(
                  context: context,
                  builder: (_) => const LastWindowCloseDialog(),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('询问弹窗展示选项并返回勾选的不再询问状态', (tester) async {
    Future<LastWindowCloseResult?>? result;
    await tester.pumpWidget(_host((future) => result = future));
    await tester.tap(find.byKey(const Key('open-close-dialog')));
    await tester.pumpAndSettle();

    expect(find.text('关闭最后一个窗口'), findsOneWidget);
    expect(find.textContaining('退出 OlivOS 并关闭托盘'), findsOneWidget);
    expect(find.text('下次不再询问（记住本次选择）'), findsOneWidget);

    await tester.tap(find.byKey(const Key('close-last-window-dont-ask')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('close-last-window-minimize')));
    await tester.pumpAndSettle();
    final minimizeResult = await result!;
    expect(minimizeResult?.action, CloseLastWindowAction.minimizeToTray);
    expect(minimizeResult?.dontAskAgain, isTrue);
  });

  testWidgets('询问弹窗退出选项与取消返回值', (tester) async {
    Future<LastWindowCloseResult?>? result;
    await tester.pumpWidget(_host((future) => result = future));
    await tester.tap(find.byKey(const Key('open-close-dialog')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('close-last-window-exit')));
    await tester.pumpAndSettle();
    final exitResult = await result!;
    expect(exitResult?.action, CloseLastWindowAction.exit);
    expect(exitResult?.dontAskAgain, isFalse);

    await tester.tap(find.byKey(const Key('open-close-dialog')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('close-last-window-cancel')));
    await tester.pumpAndSettle();
    expect(await result!, isNull);
  });
}
