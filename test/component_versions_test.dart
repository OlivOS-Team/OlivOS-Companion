import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/features/about/component_versions.dart';

void main() {
  test('从 pubspec.lock 解析组件版本', () {
    final versions = parseComponentVersions('''
packages:
  alpha:
    dependency: "direct main"
    version: "1.2.3"
  beta:
    dependency: transitive
    version: "2.0.0"
  test_tool:
    dependency: "direct dev"
    version: "3.0.0"
''');

    expect(versions.map((component) => component.name), [
      'alpha',
      'beta',
      'test_tool',
    ]);
    expect(versions.first.version, '1.2.3');
    expect(versions[1].dependency, 'transitive');
    expect(versions.last.isDevDependency, isTrue);
  });

  test('依赖图区分 Release 与仅开发依赖，并解析 git fork commit', () {
    final versions = parseComponentVersions(
      '''
packages:
  alpha:
    dependency: "direct main"
    version: "1.2.3"
  webview:
    dependency: "direct overridden"
    version: "1.0.0"
    source: git
    description:
      path: webview
      ref: abcdef1234567890
      resolved-ref: 0123456789abcdef0123456789abcdef01234567
      url: "https://example.com/fork.git"
  test_tool:
    dependency: "direct dev"
    version: "3.0.0"
  dev_helper:
    dependency: transitive
    version: "4.0.0"
''',
      packageGraphJson: jsonEncode({
        'roots': ['olivos_companion'],
        'packages': [
          {
            'name': 'olivos_companion',
            'dependencies': ['alpha', 'webview'],
            'devDependencies': ['test_tool'],
          },
          {'name': 'alpha', 'dependencies': <String>[]},
          {'name': 'webview', 'dependencies': <String>[]},
          {
            'name': 'test_tool',
            'dependencies': ['dev_helper'],
          },
          {'name': 'dev_helper', 'dependencies': <String>[]},
        ],
      }),
    );

    final byName = {
      for (final component in versions) component.name: component,
    };
    expect(byName['alpha']!.isDevDependency, isFalse);
    expect(
      byName['webview']!.gitCommit,
      '0123456789abcdef0123456789abcdef01234567',
    );
    expect(byName['webview']!.isDevDependency, isFalse);
    expect(byName['test_tool']!.isDevDependency, isTrue);
    expect(byName['dev_helper']!.isDevDependency, isTrue);
  });

  testWidgets('打包的 pubspec.lock 与依赖图可以读取', (tester) async {
    final versions = await loadComponentVersions();

    expect(versions, isNotEmpty);
    final byName = {
      for (final component in versions) component.name: component,
    };
    expect(byName['yaml']?.isDevDependency, isFalse);
    expect(byName['crypto']?.isDevDependency, isFalse);
    expect(byName['flutter_lints']?.isDevDependency, isTrue);
    expect(byName['lints']?.isDevDependency, isTrue);
    final webview = byName['flutter_inappwebview'];
    expect(webview?.gitCommit, isNotNull);
    expect(webview?.gitCommit, matches(RegExp(r'^[0-9a-f]{40}$')));
    expect(byName['flutter_inappwebview_windows']?.gitCommit, isNotNull);
  });
}
