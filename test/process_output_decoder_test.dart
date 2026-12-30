import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/process_output_decoder.dart';

/// `肃正协议` encoded as GBK/CP936, matching frozen Windows CLI output.
const _gbkSlogan = <int>[0xCB, 0xE0, 0xD5, 0xFD, 0xD0, 0xAD, 0xD2, 0xE9];

String _fakeGbkDecoder(List<int> bytes) {
  if (bytes.length >= _gbkSlogan.length) {
    final offset = bytes.length - _gbkSlogan.length;
    var same = true;
    for (var i = 0; i < _gbkSlogan.length; i++) {
      if (bytes[offset + i] != _gbkSlogan[i]) {
        same = false;
        break;
      }
    }
    if (same) {
      return '${utf8.decode(bytes.sublist(0, offset))}肃正协议';
    }
  }
  return utf8.decode(bytes, allowMalformed: true);
}

void main() {
  test('UTF-8 输出正常解码并去除 BOM', () {
    expect(
      decodeProcessOutputBytes(utf8.encode('OlivOS 1.1.0(310) - 肃正协议\r\n')),
      'OlivOS 1.1.0(310) - 肃正协议\r\n',
    );
    expect(
      decodeProcessOutputBytes(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('banner 中文'),
      ]),
      'banner 中文',
    );
    expect(decodeProcessOutputBytes(const []), '');
  });

  test('非 UTF-8 字节交给回退解码器并保留原始内容', () {
    final received = <int>[];
    final decoded = decodeProcessOutputBytes(
      <int>[...ascii.encode('OlivOS 1.1.0(310) - '), ..._gbkSlogan],
      fallbackDecoder: (bytes) {
        received.addAll(bytes);
        return 'OlivOS 1.1.0(310) - 肃正协议';
      },
    );
    expect(decoded, 'OlivOS 1.1.0(310) - 肃正协议');
    expect(received, <int>[
      ...ascii.encode('OlivOS 1.1.0(310) - '),
      ..._gbkSlogan,
    ]);
  });

  test('回退解码器抛错时仍返回带替换符的文本', () {
    final decoded = decodeProcessOutputBytes(
      _gbkSlogan,
      fallbackDecoder: (_) => throw StateError('unsupported'),
    );
    expect(decoded, contains('\uFFFD'));
  });

  test('按行解码混合编码流并处理跨块多字节与行尾', () async {
    final data = <int>[
      ...utf8.encode('源实例中文日志\n'),
      ...ascii.encode('OlivOS 1.1.0(310) - '),
      ..._gbkSlogan,
      ...ascii.encode('\r\n'),
      ...utf8.encode('\n'),
      ...utf8.encode('未换行结尾'),
    ];
    final chunks = <List<int>>[
      for (var i = 0; i < data.length; i += 3)
        data.sublist(i, min(i + 3, data.length)),
    ];
    final lines = await decodeProcessOutputLines(
      Stream<List<int>>.fromIterable(chunks),
      fallbackDecoder: _fakeGbkDecoder,
    ).toList();
    expect(lines, <String>['源实例中文日志', 'OlivOS 1.1.0(310) - 肃正协议', '', '未换行结尾']);
  });

  test('Windows 上使用系统 ANSI 代码页解码 GBK 输出', () {
    final decoded = decodeProcessOutputBytes(<int>[
      ...ascii.encode('OlivOS 1.1.0(310) - '),
      ..._gbkSlogan,
    ]);
    if (Platform.isWindows &&
        Platform.localeName.toLowerCase().startsWith('zh')) {
      expect(decoded, 'OlivOS 1.1.0(310) - 肃正协议');
    } else if (!Platform.isWindows) {
      expect(decoded, contains('\uFFFD'));
    }
  });
}
