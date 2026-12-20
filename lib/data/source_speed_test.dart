import 'dart:async';

import 'package:http/http.dart' as http;

import '../models/network_settings.dart';
import 'network_client.dart';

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
/// proxy station against a small GitHub API endpoint.
class SourceSpeedTester {
  SourceSpeedTester({
    SpeedTestClientProvider? clientProvider,
    Uri? target,
    this.timeout = const Duration(seconds: 15),
    this.owner = 'OlivOS-Team',
    this.repo = 'OlivOS',
  }) : _clientProvider = clientProvider ?? NetworkClientFactory.create,
       target =
           target ??
           Uri.parse('https://api.github.com/repos/OlivOS-Team/OlivOS');

  static const _headers = <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'OlivOS-Companion',
  };

  final SpeedTestClientProvider _clientProvider;
  final Uri target;
  final Duration timeout;
  final String owner;
  final String repo;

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
    try {
      client = await _clientProvider(network);
      final response = await client
          .get(uri, headers: _headers)
          .timeout(timeout);
      stopwatch.stop();
      if (response.statusCode != 200) {
        return SourceSpeedTestResult(
          sourceId: sourceId,
          sourceName: sourceName,
          success: false,
          error: 'HTTP ${response.statusCode}',
        );
      }
      final bytes = response.bodyBytes.length;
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
      stopwatch.stop();
      return SourceSpeedTestResult(
        sourceId: sourceId,
        sourceName: sourceName,
        success: false,
        error: '$error',
      );
    } finally {
      client?.close();
    }
  }
}
