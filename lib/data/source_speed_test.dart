import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../models/network_settings.dart';
import 'network_client.dart';

const int speedTestFileBytes = 32768;
const String speedTestFileSha256 =
    '713fd58301a5836f9247ee80baecb554f844c097f942810591c3722c40d925fc';
const String speedTestFileUrl =
    'https://raw.githubusercontent.com/OlivOS-Team/OlivOS-Companion/main/resource/speedtest.txt';

/// Result of probing one GitHub download route.
class SourceSpeedTestResult {
  const SourceSpeedTestResult({
    required this.sourceId,
    required this.sourceName,
    required this.success,
    this.latency,
    this.bytes = 0,
    this.bytesPerSecond,
    this.error,
  });

  final String sourceId;
  final String sourceName;
  final bool success;
  final Duration? latency;
  final int bytes;
  final double? bytesPerSecond;
  final String? error;

  bool get isDirect => sourceId == NetworkSettings.directSourceId;
}

typedef SpeedTestClientProvider = Future<http.Client> Function(
  NetworkSettings settings,
);

/// Measures latency and throughput of the direct route and every enabled
/// proxy station against the fixed speed-test file.
///
/// The default target is `resource/speedtest.txt` on the `main` branch
/// (32 KiB, SHA-256 verified). To change the file, update
/// [speedTestFileBytes] and [speedTestFileSha256] and run
/// `test/source_speed_test.dart`.
class SourceSpeedTester {
  SourceSpeedTester({
    SpeedTestClientProvider? clientProvider,
    Uri? target,
    this.timeout = const Duration(seconds: 15),
    this.owner = 'OlivOS-Team',
    this.repo = 'OlivOS-Companion',
    this.maxBytes = speedTestFileBytes,
    this.expectedSha256 = speedTestFileSha256,
  }) : _clientProvider = clientProvider ?? NetworkClientFactory.create,
       target = target ?? Uri.parse(speedTestFileUrl);

  static const _headers = <String, String>{
    'Accept-Encoding': 'identity',
    'User-Agent': 'OlivOS-Companion',
  };

  final SpeedTestClientProvider _clientProvider;
  final Uri target;
  final Duration timeout;
  final String owner;
  final String repo;
  final int maxBytes;
  final String expectedSha256;

  Future<List<SourceSpeedTestResult>> testAll(NetworkSettings network) async {
    final stations = network.proxyStations
        .where((station) => station.enabled)
        .toList(growable: false);
    return Future.wait(<Future<SourceSpeedTestResult>>[
      _testSource(
        network,
        NetworkSettings.directSourceId,
        'GitHub Direct',
        null,
      ),
      for (final station in stations)
        _testSource(network, station.id, station.name, station),
    ]);
  }

  Future<SourceSpeedTestResult> _testSource(
    NetworkSettings network,
    String sourceId,
    String sourceName,
    ProxyStation? station,
  ) async {
    final Uri? uri = station == null
        ? target
        : station.buildUri(
            target,
            variables: <String, String>{'owner': owner, 'repo': repo},
          );
    if (uri == null) {
      return SourceSpeedTestResult(
        sourceId: sourceId,
        sourceName: sourceName,
        success: false,
        error: 'Route does not support this host',
      );
    }
    final stopwatch = Stopwatch()..start();
    http.Client? client;

    SourceSpeedTestResult failure(String error) {
      stopwatch.stop();
      return SourceSpeedTestResult(
        sourceId: sourceId,
        sourceName: sourceName,
        success: false,
        error: error,
      );
    }

    Duration remaining() {
      final left = timeout - stopwatch.elapsed;
      if (left <= Duration.zero) {
        throw TimeoutException(
          'Timed out downloading speed test file',
          timeout,
        );
      }
      return left;
    }

    try {
      client = await _clientProvider(network);
      final request = http.Request('GET', uri)..headers.addAll(_headers);
      final response = await client.send(request).timeout(remaining());
      if (response.statusCode != 200) {
        await response.stream.listen((_) {}).cancel();
        return failure('HTTP ${response.statusCode}');
      }

      var bytes = 0;
      Digest? digest;
      final hashSink = sha256.startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback((digests) {
          digest = digests.single;
        }),
      );
      await for (final chunk in response.stream.timeout(remaining())) {
        bytes += chunk.length;
        if (bytes > maxBytes) {
          return failure('Response size exceeded');
        }
        hashSink.add(chunk);
        if (stopwatch.elapsed >= timeout) {
          throw TimeoutException(
            'Timed out downloading speed test file',
            timeout,
          );
        }
      }
      hashSink.close();
      if (digest.toString() != expectedSha256.toLowerCase()) {
        return failure('SHA-256 mismatch');
      }
      stopwatch.stop();
      final seconds = stopwatch.elapsedMicroseconds / 1000000;
      final speed = seconds > 0 ? bytes / seconds : null;
      return SourceSpeedTestResult(
        sourceId: sourceId,
        sourceName: sourceName,
        success: true,
        latency: stopwatch.elapsed,
        bytes: bytes,
        bytesPerSecond: speed,
      );
    } catch (error) {
      return failure('$error');
    } finally {
      client?.close();
    }
  }
}
