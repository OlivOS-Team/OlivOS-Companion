import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/system_file_launcher.dart';

void main() {
  test('openDirectory 对不存在的目录抛出错误', () async {
    await expectLater(
      const SystemFileLauncher().openDirectory(
        path: '/olivos-nonexistent-directory-for-test',
      ),
      throwsA(isA<SystemFileException>()),
    );
  });
}
