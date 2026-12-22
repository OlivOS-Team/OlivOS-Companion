import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/features/about/third_party_notices_page.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';

Widget _app(Widget home) {
  return MaterialApp(
    locale: const Locale('zh', 'CN'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: [
      ...GlobalMaterialLocalizations.delegates,
      AppLocalizations.delegate,
    ],
    theme: buildOlivOSTheme(Brightness.light),
    home: home,
  );
}

void main() {
  testWidgets('第三方组件声明页面展示文本', (tester) async {
    await tester.pumpWidget(
      _app(
        ThirdPartyNoticesPage(
          notices: Future.value(
            'THIRD-PARTY NOTICES / 第三方组件声明\nChaquopy — MIT',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('third-party-notices-page')), findsOneWidget);
    expect(find.text('第三方组件声明'), findsOneWidget);
    expect(
      find.textContaining('THIRD-PARTY NOTICES / 第三方组件声明'),
      findsOneWidget,
    );
    expect(find.textContaining('Chaquopy'), findsOneWidget);
  });

  testWidgets('第三方组件声明加载失败时显示错误', (tester) async {
    final notices = Completer<String>();
    await tester.pumpWidget(
      _app(ThirdPartyNoticesPage(notices: notices.future)),
    );
    await tester.pump();
    notices.completeError(StateError('missing asset'));
    await tester.pumpAndSettle();

    expect(find.textContaining('无法加载第三方组件声明'), findsOneWidget);
    expect(find.textContaining('missing asset'), findsOneWidget);
  });
}
