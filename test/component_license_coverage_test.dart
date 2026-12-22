import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/features/about/component_versions.dart';

Future<Set<String>> _loadNoticePackageNames() async {
  final data = await rootBundle.load('NOTICES.Z');
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  final text = utf8.decode(gzip.decode(bytes));
  final separator = '\n${'-' * 80}\n';
  final names = <String>{};
  for (final block in text.split(separator)) {
    final split = block.indexOf('\n\n');
    if (split < 0) continue;
    for (final line in block.substring(0, split).split('\n')) {
      final name = line.trim();
      if (name.isNotEmpty && !name.contains(RegExp(r'\s'))) {
        names.add(name);
      }
    }
  }
  return names;
}

void main() {
  testWidgets('每个锁定依赖都有对应的许可证条目', (tester) async {
    final versions = await loadComponentVersions();
    final noticeNames = await _loadNoticePackageNames();
    final missing = {
      for (final component in versions)
        if (!noticeNames.contains(component.name)) component.name,
    };
    expect(missing, isEmpty, reason: '缺少许可证映射: $missing');
  });

  testWidgets('打包的第三方组件声明覆盖原生与运行时组件', (tester) async {
    final text = await rootBundle.loadString('THIRD_PARTY_NOTICES.txt');
    expect(text, contains('Chaquopy'));
    expect(text, contains('Python 3.10'));
    expect(text, contains('WPE WebKit'));
    expect(text, contains('Visual C++ 2015-2022'));
    expect(text, contains('AGPL-3.0-only'));
    expect(text, contains('第三方组件声明'));
    expect(text, contains('内置 Python 包'));
    expect(text, contains('其他传递性 AndroidX / Kotlin / Android Gradle 构件'));
  });

  testWidgets('打包的 AGPL 许可文本提供中英双语对照', (tester) async {
    final data = await rootBundle.load('assets/licenses/agpl-3.0-zh-CN.txt');
    final text = utf8.decode(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    expect(text, contains('GNU Affero General Public License'));
    expect(text, contains('GNU Affero 通用公共许可证'));
    expect(text, contains('第 3 版 2007 年 11 月 19 日'));
    expect(text, contains('TERMS AND CONDITIONS'));
    expect(text, contains('条款与条件'));
  });
}
