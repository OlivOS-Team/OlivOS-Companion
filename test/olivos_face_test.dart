import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/features/instances/olivos_face.dart';

void _expectPoint(Offset actual, List<double> expected) {
  expect(actual.dx, closeTo(expected[0], 1e-4));
  expect(actual.dy, closeTo(expected[1], 1e-4));
}

void main() {
  test('文本映射与 Logo 编码一致', () {
    final data = OlivosFaceData.fromText('OlivOS');

    expect(data.groups, ['101', '001', '000', '000', '000', '011']);
    expect(data.code, '#510003');
    expect(data.components, const [
      OlivosFaceComponent(1, 1),
      OlivosFaceComponent(2, 1),
      OlivosFaceComponent(3, 2),
      OlivosFaceComponent(2, 6),
    ]);
  });

  test('中文与其他文本映射稳定', () {
    expect(OlivosFaceData.fromText('测试实例').code, '#433335');
    expect(OlivosFaceData.fromText('').code, '#521512');
    final a = OlivosFaceData.fromText('emoji😀test');
    final b = OlivosFaceData.fromText('emoji😀test');
    expect(a.groups, b.groups);
    expect(a.code, '#222124');
  });

  test('几何与站点实现逐坐标一致', () {
    final ring0 = OlivosFaceGeometry.ringPolygon(0);
    _expectPoint(ring0[0], [17.299949, 11.292557]);
    _expectPoint(ring0[1], [32.142164, 11.292557]);
    _expectPoint(ring0[2], [30.162055, 7.862906]);
    _expectPoint(ring0[3], [19.280059, 7.862906]);

    final forward1 = OlivosFaceGeometry.componentPolygon(1, 1);
    _expectPoint(forward1[1], [21.627376, 50.91959]);

    final reverse1 = OlivosFaceGeometry.componentPolygon(2, 1);
    _expectPoint(reverse1[0], [48.985082, 3.534654]);
    _expectPoint(reverse1[2], [34.36389, 22.000001]);

    final turn2 = OlivosFaceGeometry.componentPolygon(3, 2);
    _expectPoint(turn2[0], [39.065056, 23.283358]);
    _expectPoint(turn2[2], [25.584407, 53.491828]);
  });

  test('实例种子由名称、NUL 与地址组成', () {
    expect(
      olivosFaceSeedForInstance('实例一', 'http://127.0.0.1:20480'),
      '实例一\u0000http://127.0.0.1:20480',
    );
  });

  testWidgets('OlivOS 脸谱头像可正常绘制', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: OlivosFaceAvatar(seed: 'OlivOS', size: 88)),
      ),
    );
    await tester.pump();

    final facePaint = find.descendant(
      of: find.byType(OlivosFaceAvatar),
      matching: find.byType(CustomPaint),
    );
    expect(facePaint, findsOneWidget);
    final paint = tester.widget<CustomPaint>(facePaint);
    expect(paint.painter, isA<OlivosFacePainter>());
    expect((paint.painter! as OlivosFacePainter).backgroundGradient, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('应用 Logo 种子引用主页标题并映射到官方 Logo 编码', () {
    expect(olivosFaceLogoSeed, olivosAppTitle);
    expect(olivosAppTitle, 'OlivOS');
    expect(OlivosFaceData.fromText(olivosFaceLogoSeed).code, '#510003');
  });

  testWidgets('OlivOS 脸谱头像支持纯品牌色背景', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: OlivosFaceAvatar(
            seed: olivosFaceLogoSeed,
            size: 88,
            backgroundGradient: false,
          ),
        ),
      ),
    );
    await tester.pump();

    final facePaint = find.descendant(
      of: find.byType(OlivosFaceAvatar),
      matching: find.byType(CustomPaint),
    );
    final paint = tester.widget<CustomPaint>(facePaint);
    final painter = paint.painter! as OlivosFacePainter;
    expect(painter.seed, olivosFaceLogoSeed);
    expect(painter.backgroundGradient, isFalse);
    expect(tester.takeException(), isNull);
  });
}
