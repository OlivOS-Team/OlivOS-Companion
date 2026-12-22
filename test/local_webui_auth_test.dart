import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/local_webui_auth.dart';

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('scryptDerive 符合 RFC 7914 测试向量', () {
    final digest = scryptDerive(
      const [],
      const [],
      n: 16,
      r: 1,
      p: 1,
      keyLength: 64,
    );
    expect(
      _hex(digest),
      '77d6576238657b203b19ca42c18a0497'
      'f16b4844e3074ae8dfdffa3fede21442'
      'fcd0069ded0948f8326a753a0fc81f17'
      'e8d3e0fb2e0d3628cf35e20c38d18906',
    );
  });

  test('LocalWebUiAuth 与 OlivOS authAPI 的 scrypt 记录兼容', () {
    final salt = List<int>.from([
      0x00,
      0x11,
      0x22,
      0x33,
      0x44,
      0x55,
      0x66,
      0x77,
      0x88,
      0x99,
      0xaa,
      0xbb,
      0xcc,
      0xdd,
      0xee,
      0xff,
    ]);
    final digest = scryptDerive(utf8.encode('test-password-123'), salt);
    expect(
      _hex(digest),
      'a455522e74d20e05ad8be58c6fd8c37e'
      '8532067f62e00ea17f35a0633236ce69',
    );
    final record = <String, Object?>{
      'version': 1,
      'algorithm': 'scrypt',
      'n': 16384,
      'r': 8,
      'p': 1,
      'salt': _hex(salt),
      'hash': _hex(digest),
      'revision': '000102030405060708090a0b0c0d0e0f',
    };
    expect(LocalWebUiAuth.isValidRecord(record), isTrue);
    expect(LocalWebUiAuth.verifyPassword('test-password-123', record), isTrue);
    expect(LocalWebUiAuth.verifyPassword('wrong-password', record), isFalse);
  });

  test('ensureAuthFile force 为 true 时强制覆盖匹配密码的旧记录', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-auth-force-');
    addTearDown(() => temp.delete(recursive: true));
    final authPath = '${temp.path}/conf/webui_auth.json';

    await LocalWebUiAuth.ensureAuthFile(
      path: authPath,
      password: 'same-password-123',
    );
    final before = await File(authPath).readAsString();
    final beforeRecord = jsonDecode(before) as Map<String, dynamic>;

    await LocalWebUiAuth.ensureAuthFile(
      path: authPath,
      password: 'same-password-123',
      force: true,
    );
    final after = await File(authPath).readAsString();
    final afterRecord = jsonDecode(after) as Map<String, dynamic>;

    expect(after, isNot(before));
    expect(afterRecord['revision'], isNot(beforeRecord['revision']));
    expect(
      LocalWebUiAuth.verifyPassword('same-password-123', afterRecord),
      isTrue,
    );
    expect(
      LocalWebUiAuth.verifyPassword('same-password-123', beforeRecord),
      isTrue,
    );
  });

  test('ensureAuthFile 保留匹配密码并重置不匹配/损坏文件', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-auth-');
    addTearDown(() => temp.delete(recursive: true));
    final authPath = '${temp.path}/conf/webui_auth.json';

    await LocalWebUiAuth.ensureAuthFile(
      path: authPath,
      password: 'new-password-123',
    );
    final first = await File(authPath).readAsString();
    final decoded = jsonDecode(first) as Map<String, dynamic>;
    expect(LocalWebUiAuth.verifyPassword('new-password-123', decoded), isTrue);

    await LocalWebUiAuth.ensureAuthFile(
      path: authPath,
      password: 'new-password-123',
    );
    expect(await File(authPath).readAsString(), first);

    await LocalWebUiAuth.ensureAuthFile(
      path: authPath,
      password: 'another-password-456',
    );
    final updated =
        jsonDecode(await File(authPath).readAsString()) as Map<String, dynamic>;
    expect(
      LocalWebUiAuth.verifyPassword('another-password-456', updated),
      isTrue,
    );
    expect(LocalWebUiAuth.verifyPassword('new-password-123', updated), isFalse);

    await File(authPath).writeAsString('not json');
    await LocalWebUiAuth.ensureAuthFile(
      path: authPath,
      password: 'another-password-456',
    );
    final repaired =
        jsonDecode(await File(authPath).readAsString()) as Map<String, dynamic>;
    expect(
      LocalWebUiAuth.verifyPassword('another-password-456', repaired),
      isTrue,
    );
  });
}
