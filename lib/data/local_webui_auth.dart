import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const int localWebUiScryptN = 16384;
const int localWebUiScryptR = 8;
const int localWebUiScryptP = 1;
const int localWebUiAuthKeyLength = 32;

/// Derives a key using scrypt (RFC 7914).
List<int> scryptDerive(
  List<int> password,
  List<int> salt, {
  int n = localWebUiScryptN,
  int r = localWebUiScryptR,
  int p = localWebUiScryptP,
  int keyLength = localWebUiAuthKeyLength,
}) {
  if (n <= 1 || (n & (n - 1)) != 0) {
    throw ArgumentError.value(n, 'n', 'must be a power of two greater than 1');
  }
  if (r <= 0 || p <= 0 || keyLength <= 0) {
    throw ArgumentError('Invalid scrypt parameters');
  }
  final blockSize = 128 * r;
  final b = _pbkdf2HmacSha256(password, salt, p * blockSize);
  final mixed = Uint8List(p * blockSize);
  for (var i = 0; i < p; i++) {
    final slice = Uint8List.fromList(
      b.sublist(i * blockSize, (i + 1) * blockSize),
    );
    final romix = _roMix(slice, n, r);
    mixed.setRange(i * blockSize, (i + 1) * blockSize, romix);
  }
  return _pbkdf2HmacSha256(password, mixed, keyLength);
}

List<int> _pbkdf2HmacSha256(List<int> password, List<int> salt, int keyLength) {
  final hmac = Hmac(sha256, password);
  final blocks = (keyLength + 31) ~/ 32;
  final output = Uint8List(blocks * 32);
  final input = Uint8List(salt.length + 4)..setRange(0, salt.length, salt);
  for (var block = 1; block <= blocks; block++) {
    input[salt.length] = (block >> 24) & 0xff;
    input[salt.length + 1] = (block >> 16) & 0xff;
    input[salt.length + 2] = (block >> 8) & 0xff;
    input[salt.length + 3] = block & 0xff;
    final digest = hmac.convert(input).bytes;
    output.setRange((block - 1) * 32, block * 32, digest);
  }
  return output.sublist(0, keyLength);
}

Uint8List _roMix(Uint8List block, int n, int r) {
  final words = 32 * r;
  final x = Uint32List(words);
  for (var i = 0; i < words; i++) {
    final offset = i * 4;
    x[i] =
        block[offset] |
        (block[offset + 1] << 8) |
        (block[offset + 2] << 16) |
        (block[offset + 3] << 24);
  }
  final v = List<Uint32List>.generate(
    n,
    (_) => Uint32List(words),
    growable: false,
  );
  final scratch = Uint32List(words);
  final salsa = Uint32List(16);
  final salsaOriginal = Uint32List(16);
  var current = x;
  var next = scratch;
  for (var i = 0; i < n; i++) {
    v[i].setAll(0, current);
    _blockMix(current, next, r, salsa, salsaOriginal);
    final swap = current;
    current = next;
    next = swap;
  }
  for (var i = 0; i < n; i++) {
    final j = current[(2 * r - 1) * 16] & (n - 1);
    final reference = v[j];
    for (var k = 0; k < words; k++) {
      current[k] ^= reference[k];
    }
    _blockMix(current, next, r, salsa, salsaOriginal);
    final swap = current;
    current = next;
    next = swap;
  }
  final result = Uint8List(words * 4);
  for (var i = 0; i < words; i++) {
    final value = current[i];
    final offset = i * 4;
    result[offset] = value & 0xff;
    result[offset + 1] = (value >> 8) & 0xff;
    result[offset + 2] = (value >> 16) & 0xff;
    result[offset + 3] = (value >> 24) & 0xff;
  }
  return result;
}

void _blockMix(
  Uint32List input,
  Uint32List output,
  int r,
  Uint32List x,
  Uint32List original,
) {
  final blocks = 2 * r;
  final lastOffset = (blocks - 1) * 16;
  for (var i = 0; i < 16; i++) {
    x[i] = input[lastOffset + i];
  }
  for (var block = 0; block < blocks; block++) {
    final offset = block * 16;
    for (var i = 0; i < 16; i++) {
      x[i] ^= input[offset + i];
    }
    _salsa208(x, original);
    final targetBlock = block.isEven ? block ~/ 2 : r + block ~/ 2;
    output.setRange(targetBlock * 16, targetBlock * 16 + 16, x);
  }
}

void _salsa208(Uint32List x, Uint32List original) {
  original.setAll(0, x);
  for (var i = 0; i < 4; i++) {
    _salsaQuarter(x, 0, 4, 8, 12);
    _salsaQuarter(x, 5, 9, 13, 1);
    _salsaQuarter(x, 10, 14, 2, 6);
    _salsaQuarter(x, 15, 3, 7, 11);
    _salsaQuarter(x, 0, 1, 2, 3);
    _salsaQuarter(x, 5, 6, 7, 4);
    _salsaQuarter(x, 10, 11, 8, 9);
    _salsaQuarter(x, 15, 12, 13, 14);
  }
  for (var i = 0; i < 16; i++) {
    x[i] = (x[i] + original[i]) & 0xffffffff;
  }
}

void _salsaQuarter(Uint32List x, int a, int b, int c, int d) {
  x[b] ^= _rotl32((x[a] + x[d]) & 0xffffffff, 7);
  x[c] ^= _rotl32((x[b] + x[a]) & 0xffffffff, 9);
  x[d] ^= _rotl32((x[c] + x[b]) & 0xffffffff, 13);
  x[a] ^= _rotl32((x[d] + x[c]) & 0xffffffff, 18);
}

int _rotl32(int value, int shift) {
  final masked = value & 0xffffffff;
  return ((masked << shift) & 0xffffffff) | (masked >> (32 - shift));
}

String _hexEncode(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

List<int>? _hexDecode(Object? value, int expectedBytes) {
  if (value is! String ||
      value.length != expectedBytes * 2 ||
      !RegExp(r'^[0-9a-fA-F]+$').hasMatch(value)) {
    return null;
  }
  final result = Uint8List(expectedBytes);
  for (var i = 0; i < expectedBytes; i++) {
    result[i] = int.parse(value.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return result;
}

/// Generates and verifies OlivOS WebUI scrypt auth records.
///
/// This is the only implementation that writes `conf/webui_auth.json` across
/// all Companion platforms and runtime modes. When upgrading OlivOS, verify
/// that `OlivOS/webUI/authAPI.py` still uses version 1 with
/// scrypt(16384, 8, 1) before relying on this format.
class LocalWebUiAuth {
  static Map<String, Object?> generateRecord(
    String password, {
    Random? random,
  }) {
    if (password.isEmpty) {
      throw ArgumentError.value(password, 'password', 'must not be empty');
    }
    final rng = random ?? Random.secure();
    final salt = List<int>.generate(16, (_) => rng.nextInt(256));
    final digest = scryptDerive(utf8.encode(password), salt);
    final revision = List<int>.generate(16, (_) => rng.nextInt(256));
    return <String, Object?>{
      'version': 1,
      'algorithm': 'scrypt',
      'n': localWebUiScryptN,
      'r': localWebUiScryptR,
      'p': localWebUiScryptP,
      'salt': _hexEncode(salt),
      'hash': _hexEncode(digest),
      'revision': _hexEncode(revision),
    };
  }

  static bool isValidRecord(Object? raw) {
    if (raw is! Map) return false;
    if (raw['version'] != 1 || raw['algorithm'] != 'scrypt') return false;
    if (raw['n'] != localWebUiScryptN ||
        raw['r'] != localWebUiScryptR ||
        raw['p'] != localWebUiScryptP) {
      return false;
    }
    if (_hexDecode(raw['salt'], 16) == null) return false;
    if (_hexDecode(raw['hash'], 32) == null) return false;
    if (_hexDecode(raw['revision'], 16) == null) return false;
    return true;
  }

  static bool verifyPassword(String password, Object? raw) {
    if (password.isEmpty || !isValidRecord(raw) || raw is! Map) return false;
    final salt = _hexDecode(raw['salt'], 16)!;
    final expected = _hexDecode(raw['hash'], 32)!;
    final actual = scryptDerive(utf8.encode(password), salt);
    if (actual.length != expected.length) return false;
    var diff = 0;
    for (var i = 0; i < actual.length; i++) {
      diff |= actual[i] ^ expected[i];
    }
    return diff == 0;
  }

  static Future<void> ensureAuthFile({
    required String path,
    required String password,
    bool force = false,
  }) async {
    final file = File(path);
    if (!force && await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (verifyPassword(password, decoded)) return;
      } catch (_) {
        // Replace corrupted or unreadable auth records.
      }
    }
    final record = generateRecord(password);
    await file.parent.create(recursive: true);
    final temporary = File(
      '$path.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await temporary.writeAsString(
        '${const JsonEncoder.withIndent('  ').convert(record)}\n',
        flush: true,
      );
      if (!Platform.isWindows) {
        try {
          await Process.run('chmod', ['600', temporary.path]);
        } catch (_) {
          // Best-effort permission tightening.
        }
      }
      try {
        await temporary.rename(file.path);
      } catch (_) {
        if (await file.exists()) {
          await file.delete();
        }
        await temporary.rename(file.path);
      }
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
  }
}
