import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/features/local/local_change_port_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';

Future<ValueNotifier<int?>> _openDialog(
  WidgetTester tester, {
  required int initialPort,
  Set<int> reservedPorts = const <int>{},
  Future<bool> Function(int port)? checker,
}) async {
  final result = ValueNotifier<int?>(null);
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
              key: const Key('open-change-port-dialog'),
              onPressed: () async {
                result.value = await showDialog<int>(
                  context: context,
                  builder: (_) => LocalChangePortDialog(
                    initialPort: initialPort,
                    reservedPorts: reservedPorts,
                    portAvailabilityChecker: checker,
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open-change-port-dialog')));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  testWidgets('修改端口校验格式、保留端口与占用并返回新端口', (tester) async {
    var checkedPort = 0;
    final result = await _openDialog(
      tester,
      initialPort: 20480,
      reservedPorts: const {20481},
      checker: (port) async {
        checkedPort = port;
        return port == 20482;
      },
    );
    expect(find.text('修改端口'), findsOneWidget);
    final field = find.byKey(const Key('local-change-port-field'));
    expect(tester.widget<TextField>(field).controller!.text, '20480');

    await tester.enterText(field, 'abc');
    await tester.tap(find.byKey(const Key('local-change-port-confirm')));
    await tester.pump();
    expect(find.text('端口必须是 1–65535 的整数'), findsOneWidget);
    expect(checkedPort, 0);

    await tester.enterText(field, '20481');
    await tester.tap(find.byKey(const Key('local-change-port-confirm')));
    await tester.pump();
    expect(find.text('端口 20481 已被其他本地实例使用'), findsOneWidget);
    expect(checkedPort, 0);

    await tester.enterText(field, '20483');
    await tester.tap(find.byKey(const Key('local-change-port-confirm')));
    await tester.pumpAndSettle();
    expect(checkedPort, 20483);
    expect(find.text('端口 20483 已被其他程序占用'), findsOneWidget);
    expect(result.value, isNull);

    await tester.enterText(field, '20482');
    await tester.tap(find.byKey(const Key('local-change-port-confirm')));
    await tester.pumpAndSettle();
    expect(checkedPort, 20482);
    expect(find.byType(LocalChangePortDialog), findsNothing);
    expect(result.value, 20482);
  });

  testWidgets('端口未变化时直接关闭不修改', (tester) async {
    var checked = false;
    final result = await _openDialog(
      tester,
      initialPort: 20480,
      checker: (_) async {
        checked = true;
        return true;
      },
    );
    await tester.tap(find.byKey(const Key('local-change-port-confirm')));
    await tester.pumpAndSettle();
    expect(checked, isFalse);
    expect(find.byType(LocalChangePortDialog), findsNothing);
    expect(result.value, isNull);
  });
}
