import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/features/local/local_deployment_progress_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/local_deployment_progress.dart';

void main() {
  testWidgets('独立进度弹窗提供取消按钮并在取消中显示醒目转圈', (tester) async {
    final progress = ValueNotifier<LocalDeploymentProgress?>(null);
    addTearDown(progress.dispose);
    var cancelled = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: [
          ...GlobalMaterialLocalizations.delegates,
          AppLocalizations.delegate,
        ],
        theme: buildOlivOSTheme(Brightness.light),
        home: Scaffold(
          body: LocalDeploymentProgressDialog(
            profileName: '测试实例',
            progress: progress,
            onCancel: () => cancelled++,
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('local-deployment-cancel')), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-deployment-cancel')));
    await tester.pump();

    expect(cancelled, 1);
    expect(
      find.byKey(const Key('local-deployment-cancelling')),
      findsOneWidget,
    );
    expect(find.text('正在取消…'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    final button = tester.widget<TextButton>(
      find.byKey(const Key('local-deployment-cancel')),
    );
    expect(button.onPressed, isNull);
  });
}
