import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Decodes text captured from a child process, falling back to the platform
/// ANSI code page when the bytes are not valid UTF-8.
///
/// Source instances emit UTF-8 because the companion sets `PYTHONUTF8` and
/// `PYTHONIOENCODING`. Frozen Windows CLI builds (PyInstaller) ignore those
/// variables and write stdout/stderr with the system ANSI code page (for
/// example CP936/GBK on Chinese Windows), so a strict UTF-8 decode fails and
/// the bytes are decoded with `MultiByteToWideChar(CP_ACP)` instead.
String decodeProcessOutputBytes(
  List<int> bytes, {
  String Function(List<int> bytes)? fallbackDecoder,
}) {
  if (bytes.isEmpty) return '';
  final body = _stripUtf8Bom(bytes);
  try {
    return utf8.decode(body);
  } on FormatException {
    return _fallbackDecode(body, fallbackDecoder);
  }
}

/// Splits a byte stream into lines and decodes each line independently.
///
/// A single process may mix encodings on different lines (for example a
/// UTF-8 booter banner followed by ANSI-encoded OlivOS logging), so detection
/// happens per line instead of once per stream. `\r\n` terminators are
/// normalized away like [LineSplitter].
Stream<String> decodeProcessOutputLines(
  Stream<List<int>> output, {
  String Function(List<int> bytes)? fallbackDecoder,
}) async* {
  final pending = <int>[];
  await for (final chunk in output) {
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      if (chunk[i] != 0x0A) continue;
      pending.addAll(chunk.getRange(start, i));
      if (pending.isNotEmpty && pending.last == 0x0D) {
        pending.removeLast();
      }
      yield decodeProcessOutputBytes(pending, fallbackDecoder: fallbackDecoder);
      pending.clear();
      start = i + 1;
    }
    if (start < chunk.length) {
      pending.addAll(chunk.getRange(start, chunk.length));
    }
  }
  if (pending.isNotEmpty) {
    if (pending.last == 0x0D) pending.removeLast();
    yield decodeProcessOutputBytes(pending, fallbackDecoder: fallbackDecoder);
  }
}

/// Default fallback used when strict UTF-8 decoding fails.
String decodeProcessOutputFallback(List<int> bytes) {
  if (Platform.isWindows && bytes.isNotEmpty) {
    final decoded = _decodeWindowsAnsi(bytes);
    if (decoded != null) return decoded;
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String _fallbackDecode(
  List<int> bytes,
  String Function(List<int> bytes)? fallbackDecoder,
) {
  try {
    return (fallbackDecoder ?? decodeProcessOutputFallback)(bytes);
  } catch (_) {
    return utf8.decode(bytes, allowMalformed: true);
  }
}

List<int> _stripUtf8Bom(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return bytes.sublist(3);
  }
  return bytes;
}

typedef _MultiByteToWideCharNative = Int32 Function(
  Uint32 codePage,
  Uint32 flags,
  Pointer<Uint8> source,
  Int32 sourceLength,
  Pointer<Uint16> destination,
  Int32 destinationLength,
);
typedef _MultiByteToWideCharDart = int Function(
  int codePage,
  int flags,
  Pointer<Uint8> source,
  int sourceLength,
  Pointer<Uint16> destination,
  int destinationLength,
);

_MultiByteToWideCharDart? _cachedMultiByteToWideChar;

_MultiByteToWideCharDart _multiByteToWideChar() {
  final cached = _cachedMultiByteToWideChar;
  if (cached != null) return cached;
  final library = DynamicLibrary.open('kernel32.dll');
  final function = library
      .lookupFunction<_MultiByteToWideCharNative, _MultiByteToWideCharDart>(
        'MultiByteToWideChar',
      );
  _cachedMultiByteToWideChar = function;
  return function;
}

String? _decodeWindowsAnsi(List<int> bytes) {
  try {
    final multiByteToWideChar = _multiByteToWideChar();
    final source = calloc<Uint8>(bytes.length);
    try {
      for (var i = 0; i < bytes.length; i++) {
        source[i] = bytes[i] & 0xFF;
      }
      // CP_ACP (0) decodes with the system ANSI code page. Passing 0 for the
      // destination size returns the required UTF-16 code unit count.
      final length = multiByteToWideChar(
        0,
        0,
        source,
        bytes.length,
        nullptr,
        0,
      );
      if (length <= 0) return null;
      final buffer = calloc<Uint16>(length);
      try {
        final written = multiByteToWideChar(
          0,
          0,
          source,
          bytes.length,
          buffer,
          length,
        );
        if (written <= 0) return null;
        return buffer.cast<Utf16>().toDartString(length: written);
      } finally {
        calloc.free(buffer);
      }
    } finally {
      calloc.free(source);
    }
  } catch (_) {
    return null;
  }
}
