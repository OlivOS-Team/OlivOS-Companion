import 'dart:convert';

import 'package:http/http.dart' as http;

enum AuthFailure {
  malformedResponse,
  invalidCredentials,
  rateLimited,
  httpError,
}

class AuthException implements Exception {
  const AuthException(this.failure, {this.statusCode, this.cause});

  final AuthFailure failure;
  final int? statusCode;
  final Object? cause;

  @override
  String toString() =>
      'AuthException(${failure.name}, statusCode: $statusCode, cause: $cause)';
}

class OlivOSVersion {
  const OlivOSVersion({required this.version, this.slogan});

  final String version;
  final String? slogan;
}

class AuthService {
  AuthService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  /// Reads the public version block from the WebUI health endpoint.
  ///
  /// This endpoint intentionally does not require a token; failures are
  /// non-fatal because the cached version is only decorative.
  Future<OlivOSVersion?> fetchVersion({
    required String baseUrl,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    try {
      final response = await _client
          .get(Uri.parse('$baseUrl/api/health'))
          .timeout(timeout);
      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) return null;

      final version = decoded['version'];
      if (version is! String || version.trim().isEmpty) return null;

      final rawSlogan = decoded['version_slogan'];
      final slogan = rawSlogan is String ? rawSlogan.trim() : '';
      return OlivOSVersion(
        version: version.trim(),
        slogan: slogan.isEmpty ? null : slogan,
      );
    } catch (_) {
      return null;
    }
  }

  Future<String> login({
    required String baseUrl,
    required String password,
  }) async {
    final response = await _client
        .post(
          Uri.parse('$baseUrl/api/login'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'password': password}),
        )
        .timeout(const Duration(seconds: 10));

    if (response.statusCode == 200) {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final token = decoded['browser_token'];
        if (token is String && token.startsWith('webui.')) {
          return token;
        }
      }
      throw const AuthException(AuthFailure.malformedResponse);
    }
    if (response.statusCode == 401) {
      throw const AuthException(AuthFailure.invalidCredentials);
    }
    if (response.statusCode == 429) {
      throw const AuthException(AuthFailure.rateLimited);
    }
    throw AuthException(AuthFailure.httpError, statusCode: response.statusCode);
  }

  /// LocalStorage key the WebUI frontend reads for its language.
  static const String webUiLanguageKey = 'olivos.webui.language';

  /// Language used when the WebUI frontend does not support the tray language.
  static const String webUiFallbackLanguage = 'en-US';

  /// WebUI 在启动时读取这些 key；只对实例自身的 origin 生效。
  String injectionScript({
    required String origin,
    String? token,
    bool? darkMode,
    String? language,
  }) {
    final originLiteral = jsonEncode(origin);
    final tokenLine = token == null || token.isEmpty
        ? ''
        : "localStorage.setItem('olivos.webui.token', ${jsonEncode(token)});";
    final themeLine = darkMode == null
        ? ''
        : "localStorage.setItem('olivos.webui.theme', '${darkMode ? 'dark' : 'light'}');";
    final languageScript = _languageScript(language);
    return '''
(function () {
  try {
    if (location.origin === $originLiteral) {
      $themeLine
      $tokenLine
      $languageScript
    }
  } catch (_) {}
})();
''';
  }

  /// Writes the tray language and keeps it aligned with the languages the
  /// loaded WebUI frontend actually supports, falling back to English.
  String _languageScript(String? language) {
    final preferred = language?.trim() ?? '';
    if (preferred.isEmpty) return '';
    return '''
      try {
        localStorage.setItem('$webUiLanguageKey', ${jsonEncode(preferred)});
      } catch (_) {}
      (function () {
        var preferred = ${jsonEncode(preferred)};
        var fallback = '$webUiFallbackLanguage';
        var key = '$webUiLanguageKey';
        function syncLanguage() {
          var i18n = window.OlivOSI18N;
          if (!i18n) return;
          var supported = Array.isArray(i18n.supported) ? i18n.supported : [];
          var target = supported.indexOf(preferred) === -1 ? fallback : preferred;
          try {
            localStorage.setItem(key, target);
          } catch (_) {}
          try {
            var current = typeof i18n.getLanguage === 'function' ? i18n.getLanguage() : null;
            if (typeof i18n.setLanguage === 'function' && current !== target) {
              i18n.setLanguage(target);
            }
          } catch (_) {}
        }
        document.addEventListener('DOMContentLoaded', syncLanguage);
        window.addEventListener('load', syncLanguage);
        setTimeout(syncLanguage, 0);
      })();''';
  }
}
