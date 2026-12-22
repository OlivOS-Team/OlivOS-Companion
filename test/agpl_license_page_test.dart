import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/features/about/agpl_license_page.dart';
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
  testWidgets('AGPL 许可证页面展示中英对照文本', (tester) async {
    await tester.pumpWidget(
      _app(
        AgplLicensePage(
          licenseText: Future.value(
            'GNU Affero General Public License\nGNU Affero 通用公共许可证',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('agpl-license-page')), findsOneWidget);
    expect(find.text('AGPL-3.0 许可证（中英对照）'), findsOneWidget);
    expect(
      find.textContaining('GNU Affero General Public License'),
      findsOneWidget,
    );
    expect(find.textContaining('GNU Affero 通用公共许可证'), findsOneWidget);
  });

  testWidgets('右上角按钮打开英文原文网页', (tester) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      _app(
        AgplLicensePage(
          licenseText: Future.value('GNU Affero General Public License'),
          openOriginal: (uri) async {
            opened.add(uri);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('英文原文'), findsOneWidget);
    await tester.tap(find.byKey(const Key('agpl-open-english')));
    await tester.pump();

    expect(opened, [
      Uri.parse('https://www.gnu.org/licenses/agpl-3.0.en.html'),
    ]);
  });

  testWidgets('AGPL 许可证加载失败时显示错误', (tester) async {
    final licenseText = Completer<String>();
    await tester.pumpWidget(
      _app(AgplLicensePage(licenseText: licenseText.future)),
    );
    await tester.pump();
    licenseText.completeError(StateError('missing asset'));
    await tester.pumpAndSettle();

    expect(find.textContaining('无法加载 AGPL-3.0 许可证'), findsOneWidget);
    expect(find.textContaining('missing asset'), findsOneWidget);
  });

  testWidgets('移除 AGPL 文本开头的 UTF-8 BOM', (tester) async {
    await tester.pumpWidget(
      _app(
        AgplLicensePage(licenseText: Future.value('\uFEFFGNU Affero 通用公共许可证')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('\uFEFF'), findsNothing);
    expect(find.textContaining('GNU Affero 通用公共许可证'), findsOneWidget);
  });
}
