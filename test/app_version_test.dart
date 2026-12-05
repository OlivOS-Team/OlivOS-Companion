import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/features/about/app_version.dart';

import 'support/app_version.dart';

void main() {
  test('解析 pubspec 中的版本与构建号', () {
    final version = AppVersion.parse('''
name: example
version: 0.2.7+14
''');

    expect(version.version, '0.2.7');
    expect(version.buildNumber, '14');
    expect(version.fullVersion, '0.2.7+14');
  });

  test('构建号超过 999 时仍保持原值', () {
    final version = AppVersion.parse('''
name: example
version: 0.2.7+1000
''');

    expect(version.version, '0.2.7');
    expect(version.buildNumber, '1000');
    expect(version.fullVersion, '0.2.7+1000');
  });

  test('没有构建号时只显示语义版本', () {
    final version = AppVersion.parse('''
name: example
version: 0.2.7
''');

    expect(version.buildNumber, isEmpty);
    expect(version.fullVersion, '0.2.7');
  });

  testWidgets('打包的 pubspec.yaml 可以读取', (tester) async {
    final bundled = await loadAppVersion();
    final expected = AppVersionFixture.load();

    expect(bundled.fullVersion, expected.fullVersion);
  });
}
