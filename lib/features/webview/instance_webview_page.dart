import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/auth_service.dart';
import '../../data/instance_store.dart';
import '../../data/web_view_environment.dart';
import '../../core/system_ui_service.dart';
import '../../core/title_bar_palette.dart';
import '../../core/webui_language.dart';
import '../../core/window_theme_service.dart';
import '../../l10n/app_error_localizations.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../state/theme_mode_provider.dart';
import '../about/easter_egg_mode.dart';

/// WebUI 的退出登录是页面内按钮；点击后通知原生页面退出。
const _webUiLogoutBridge = r'''
(function () {
  if (window.__olivosLogoutBound) return;
  window.__olivosLogoutBound = true;
  document.addEventListener('click', function (event) {
    var target = event.target;
    if (!target || !target.closest) return;
    if (!target.closest('#logout, button[aria-label="退出登录"]')) return;
    try {
      if (window.flutter_inappwebview) {
        window.flutter_inappwebview.callHandler('olivosLogout');
      }
    } catch (_) {}
  }, true);
})();
''';

/// 观察 WebUI 的明暗和主题，并把顶部 header 的背景色同步给原生标题栏。
const _webUiThemeBridge = r'''
(function () {
  if (window.__olivosThemeBound) return;
  window.__olivosThemeBound = true;
  var lastPayload = '';

  function parseColor(value) {
    if (!value) return null;
    var text = String(value).trim();
    var hex = /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.exec(text);
    if (hex) {
      var digits = hex[1];
      if (digits.length === 3) {
        digits = digits.split('').map(function (digit) {
          return digit + digit;
        }).join('');
      }
      if (digits.length === 8) {
        if (parseInt(digits.slice(6), 16) !== 255) return null;
        digits = digits.slice(0, 6);
      }
      return parseInt(digits, 16);
    }
    var rgb = /^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(?:\s*,\s*([\d.]+))?\s*\)$/.exec(text);
    if (!rgb) return null;
    var alpha = rgb[4] == null ? 1 : parseFloat(rgb[4]);
    if (alpha < 1) return null;
    var red = parseInt(rgb[1], 10);
    var green = parseInt(rgb[2], 10);
    var blue = parseInt(rgb[3], 10);
    if (red > 255 || green > 255 || blue > 255) return null;
    return (red << 16) | (green << 8) | blue;
  }

  function headerColor() {
    var selectors = ['#shell > main > header', 'body'];
    for (var i = 0; i < selectors.length; i++) {
      var node = document.querySelector(selectors[i]);
      if (!node) continue;
      var color = parseColor(getComputedStyle(node).backgroundColor);
      if (color != null) return color;
    }
    return parseColor(
      getComputedStyle(document.documentElement).getPropertyValue('--bg')
    );
  }

  function reportTheme() {
    var root = document.documentElement;
    var theme = root.dataset.theme;
    if (theme !== 'light' && theme !== 'dark') return;
    var payload = {
      theme: theme,
      themeId: root.dataset.themeId || '',
    };
    var color = headerColor();
    if (color != null) payload.headerColor = color;
    var encoded = JSON.stringify(payload);
    if (encoded === lastPayload) return;
    lastPayload = encoded;
    try {
      if (window.flutter_inappwebview) {
        window.flutter_inappwebview.callHandler('olivosThemeChanged', payload);
      }
    } catch (_) {}
  }

  new MutationObserver(reportTheme).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ['data-theme', 'data-theme-id'],
  });
  window.addEventListener('olivos:theme-applied', reportTheme);
  window.addEventListener('load', reportTheme);
  document.addEventListener('DOMContentLoaded', reportTheme);
  reportTheme();
  requestAnimationFrame(reportTheme);
  setTimeout(reportTheme, 0);
})();
''';

/// Release-mode instances manage upgrades in Companion; keep WebUI's native
/// update controls visible but disabled using the WebUI's own `:disabled` style.
const _webUiDisableUpdateBridge = r'''
(function () {
  if (window.__olivosReleaseUpdateDisabled) return;
  window.__olivosReleaseUpdateDisabled = true;
  var selectors = [
    '#check-update',
    '#update-channel-toggle',
    '#update-install',
    '#update-stop'
  ];
  function disableControls() {
    for (var i = 0; i < selectors.length; i++) {
      var nodes = document.querySelectorAll(selectors[i]);
      for (var j = 0; j < nodes.length; j++) {
        var node = nodes[j];
        if (!node.disabled) node.disabled = true;
        if (node.getAttribute('aria-disabled') !== 'true') {
          node.setAttribute('aria-disabled', 'true');
        }
      }
    }
  }
  var scheduled = false;
  function scheduleDisable() {
    if (scheduled) return;
    scheduled = true;
    Promise.resolve().then(function () {
      scheduled = false;
      disableControls();
    });
  }
  function blockEvent(event) {
    var target = event.target;
    if (!target || !target.closest) return;
    if (!target.closest(selectors.join(','))) return;
    event.preventDefault();
    event.stopImmediatePropagation();
  }
  document.addEventListener('click', blockEvent, true);
  document.addEventListener('keydown', blockEvent, true);
  new MutationObserver(scheduleDisable).observe(document.documentElement, {
    subtree: true,
    childList: true,
    attributes: true,
    attributeFilter: ['disabled']
  });
  disableControls();
  document.addEventListener('DOMContentLoaded', disableControls);
  window.addEventListener('load', disableControls);
  setTimeout(disableControls, 0);
})();
''';

/// Easter-egg diagnostics: reports the WebUI's requestAnimationFrame rate.
const _webUiFpsBridge = r'''
(function () {
  if (window.__olivosFpsBound) return;
  window.__olivosFpsBound = true;
  var frames = 0;
  var last = performance.now();
  function report(now) {
    frames++;
    var elapsed = now - last;
    if (elapsed >= 1000) {
      try {
        window.flutter_inappwebview.callHandler(
          'olivosFps',
          frames * 1000 / elapsed
        );
      } catch (_) {}
      frames = 0;
      last = now;
    }
    requestAnimationFrame(report);
  }
  requestAnimationFrame(report);
})();
''';

/// QQ schemes used by the OlivOS WebUI mobile QQ binding flow.
const _qqExternalSchemes = <String>{
  'mqqapi',
  'mqq',
  'mqqwpa',
  'wtloginmqq',
  'wtloginmqq2',
  'mqqopensdkapiv2',
  'mqqopensdkapiv3',
};

class InstanceWebViewPage extends ConsumerStatefulWidget {
  const InstanceWebViewPage({super.key, required this.profile});

  final InstanceProfile profile;

  @override
  ConsumerState<InstanceWebViewPage> createState() =>
      _InstanceWebViewPageState();
}

class _InstanceWebViewPageState extends ConsumerState<InstanceWebViewPage>
    with WidgetsBindingObserver {
  final AuthService _authService = AuthService();
  final InstanceStore _store = InstanceStore();

  InAppWebViewController? _controller;
  WebViewEnvironment? _webViewEnvironment;
  String? _token;
  AuthFailure? _authFailure;
  int? _authStatusCode;
  String? _authErrorDetail;
  String? _loadError;
  bool _preparing = true;
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  final Object _titleBarOwner = Object();
  Color? _pageAccentColor;
  bool _logoutHandled = false;
  bool _diagnosticsEnabled = false;
  String? _lastExternalUrl;
  DateTime? _lastExternalAt;
  DateTime? _suppressLoadErrorUntil;
  double? _webFps;
  double? _uiFps;
  int? _monitorHz;
  bool _refreshRatePending = false;
  Timer? _refreshRateTimer;
  int _uiFrameCount = 0;
  final Stopwatch _uiFpsWindow = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    _diagnosticsEnabled = ref.read(easterEggModeProvider);
    if (_diagnosticsEnabled) {
      SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
      WidgetsBinding.instance.addObserver(this);
      unawaited(_refreshMonitorHz());
      _refreshRateTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_refreshMonitorHz()),
      );
    }
    _prepare();
  }

  @override
  void dispose() {
    SystemUiService.clearAccent(owner: _titleBarOwner);
    unawaited(WindowThemeService.clearTitleBarAccent(owner: _titleBarOwner));
    if (_diagnosticsEnabled) {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
      WidgetsBinding.instance.removeObserver(this);
      _refreshRateTimer?.cancel();
    }
    _progress.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    unawaited(_refreshMonitorHz());
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    if (!mounted) return;
    _uiFrameCount += timings.length;
    final elapsed = _uiFpsWindow.elapsed;
    if (elapsed < const Duration(seconds: 1)) return;
    final fps = _uiFrameCount * 1000 / elapsed.inMilliseconds;
    _uiFrameCount = 0;
    _uiFpsWindow.reset();
    setState(() => _uiFps = fps);
  }

  Future<void> _refreshMonitorHz() async {
    if (!_diagnosticsEnabled || _refreshRatePending) return;
    _refreshRatePending = true;
    try {
      final hz = await WindowThemeService.refreshRate();
      if (!mounted || hz == null || hz == _monitorHz) return;
      setState(() => _monitorHz = hz);
    } finally {
      _refreshRatePending = false;
    }
  }

  void _onWebFps(Object? value) {
    if (!mounted || value is! num) return;
    setState(() => _webFps = value.toDouble());
  }

  Future<void> _prepare() async {
    AuthFailure? authFailure;
    int? authStatusCode;
    String? authErrorDetail;
    String? token;

    unawaited(_cacheVersion());
    final webViewEnvironmentFuture = WebViewEnvironmentService.ensure();

    if (widget.profile.autoLogin) {
      final password = await _store.readPassword(widget.profile.id);
      if (password != null && password.isNotEmpty) {
        try {
          token = await _authService.login(
            baseUrl: widget.profile.baseUrl,
            password: password,
          );
        } on AuthException catch (error) {
          authFailure = error.failure;
          authStatusCode = error.statusCode;
        } catch (error) {
          authErrorDetail = '$error';
        }
      }
    }

    final webViewEnvironment = await webViewEnvironmentFuture;
    if (!mounted) return;
    setState(() {
      _preparing = false;
      _webViewEnvironment = webViewEnvironment;
      _token = token;
      _authFailure = authFailure;
      _authStatusCode = authStatusCode;
      _authErrorDetail = authErrorDetail;
    });
  }

  Future<void> _cacheVersion() async {
    final version = await _authService.fetchVersion(
      baseUrl: widget.profile.baseUrl,
    );
    if (version == null) return;
    await _store.saveVersion(
      id: widget.profile.id,
      version: version.version,
      versionSlogan: version.slogan,
    );
  }

  Future<void> _openExternal(Uri uri) async {
    final target = uri.toString();
    final now = DateTime.now();
    if (_lastExternalUrl == target &&
        _lastExternalAt != null &&
        now.difference(_lastExternalAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastExternalUrl = target;
    _lastExternalAt = now;
    if (!await canLaunchUrl(uri)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).openLinkFailed('$uri')),
        ),
      );
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  bool _isTrustedOrigin(WebUri? url) =>
      url != null && url.origin == widget.profile.origin;

  Future<void> _openQqScheme(Uri uri) async {
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).qqLoginUnavailable),
        ),
      );
    }
  }

  Future<LaunchingExternalUriSchemeResponse?> _handleExternalUriScheme(
    InAppWebViewController controller,
    LaunchingExternalUriSchemeRequest request,
  ) async {
    final scheme = request.uri.scheme.toLowerCase();
    if (!_qqExternalSchemes.contains(scheme)) return null;

    final initiatingOrigin = request.initiatingOrigin;
    final trusted = initiatingOrigin != null
        ? initiatingOrigin.origin == widget.profile.origin
        : _isTrustedOrigin(await controller.getUrl());
    if (!trusted) {
      return LaunchingExternalUriSchemeResponse(cancel: true);
    }

    await _openQqScheme(Uri.parse(request.uri.toString()));
    return LaunchingExternalUriSchemeResponse(cancel: true);
  }

  Future<NavigationActionPolicy?> _handleNavigation(
    InAppWebViewController controller,
    NavigationAction action,
  ) async {
    final url = action.request.url;
    if (url == null) return NavigationActionPolicy.ALLOW;

    final uri = Uri.parse(url.toString());
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      if (!_qqExternalSchemes.contains(scheme)) {
        _suppressLoadErrorUntil = DateTime.now().add(
          const Duration(seconds: 2),
        );
        return NavigationActionPolicy.CANCEL;
      }
      if (!_isTrustedOrigin(await controller.getUrl())) {
        return NavigationActionPolicy.CANCEL;
      }
      _suppressLoadErrorUntil = DateTime.now().add(const Duration(seconds: 2));
      await _openQqScheme(uri);
      return NavigationActionPolicy.CANCEL;
    }
    if (uri.origin != widget.profile.origin) {
      _suppressLoadErrorUntil = DateTime.now().add(const Duration(seconds: 2));
      await _openExternal(uri);
      return NavigationActionPolicy.CANCEL;
    }
    return NavigationActionPolicy.ALLOW;
  }

  Future<bool?> _handleCreateWindow(
    InAppWebViewController controller,
    CreateWindowAction action,
  ) async {
    final url = action.request.url;
    // Windows WebView2 loads the target into the current WebView when
    // onCreateWindow returns false; opening here as well would open two tabs
    // and leave a cancelled-navigation error. Let _handleNavigation open it
    // exactly once instead.
    if (defaultTargetPlatform == TargetPlatform.windows || url == null) {
      return false;
    }
    final uri = Uri.parse(url.toString());
    final scheme = uri.scheme.toLowerCase();
    if (_qqExternalSchemes.contains(scheme)) {
      if (_isTrustedOrigin(await controller.getUrl())) {
        await _openQqScheme(uri);
      }
    } else if (scheme == 'http' || scheme == 'https') {
      await _openExternal(uri);
    }
    return false;
  }

  void _clearStatusBarAccent() {
    SystemUiService.clearAccent(owner: _titleBarOwner);
    if (mounted && _pageAccentColor != null) {
      setState(() => _pageAccentColor = null);
    }
  }

  Future<void> _handleBack() async {
    if (_controller != null && await _controller!.canGoBack()) {
      await _controller!.goBack();
      return;
    }
    _clearStatusBarAccent();
    await WindowThemeService.clearTitleBarAccent(owner: _titleBarOwner);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _syncThemeFromWebUi(Map<dynamic, dynamic> payload) async {
    if (!mounted) return;
    final theme = payload['theme'];
    if (theme == 'dark' || theme == 'light') {
      await ref
          .read(themeModeProvider.notifier)
          .setThemeMode(theme == 'dark' ? ThemeMode.dark : ThemeMode.light);
      if (!mounted) return;
    }

    final rawColor = payload['headerColor'];
    final palette = rawColor is int
        ? TitleBarPalette.fromRgb(rawColor)
        : rawColor is num
        ? TitleBarPalette.fromRgb(rawColor.toInt())
        : TitleBarPalette.parseCss(rawColor?.toString());
    if (palette == null) {
      _clearStatusBarAccent();
      await WindowThemeService.clearTitleBarAccent(owner: _titleBarOwner);
      return;
    }
    if (mounted && _pageAccentColor != palette.background) {
      setState(() => _pageAccentColor = palette.background);
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      SystemUiService.applyAccent(
        owner: _titleBarOwner,
        color: palette.background,
        dark: palette.dark,
      );
      return;
    }
    await WindowThemeService.setTitleBarAccent(
      owner: _titleBarOwner,
      color: palette.backgroundValue,
      textColor: palette.foregroundValue,
      dark: palette.dark,
    );
  }

  Future<void> _handleWebUiLogout() async {
    if (_logoutHandled) return;
    _logoutHandled = true;
    // 给 WebUI 的 /api/logout 一点时间完成，然后回到实例列表。
    await Future<void>.delayed(const Duration(milliseconds: 500));
    _clearStatusBarAccent();
    await WindowThemeService.clearTitleBarAccent(owner: _titleBarOwner);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final authErrorDetail = _authFailure != null
        ? l10n.authFailureMessage(_authFailure!, statusCode: _authStatusCode)
        : _authErrorDetail;
    final userScript = _authService.injectionScript(
      origin: widget.profile.origin,
      token: _token,
      darkMode: Theme.of(context).brightness == Brightness.dark,
      language: webUiLanguageForLocale(Localizations.localeOf(context)),
    );
    final isReleaseInstance = widget.profile.local?.isRelease ?? false;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(
        backgroundColor: _pageAccentColor,
        body: _preparing
            ? const Center(child: CircularProgressIndicator())
            : SafeArea(
                bottom: false,
                child: Stack(
                  children: [
                    Column(
                      children: [
                        if (authErrorDetail != null)
                          _Notice(
                            message: l10n.autoLoginFailed(authErrorDetail),
                            icon: Icons.error_outline,
                            background: colorScheme.errorContainer,
                            border: colorScheme.error.withValues(alpha: 0.35),
                            foreground: colorScheme.onErrorContainer,
                          ),
                        if (_loadError != null)
                          _Notice(
                            message: l10n.pageLoadFailed(_loadError!),
                            icon: Icons.info_outline,
                            background: colorScheme.surfaceContainerHighest,
                            border: colorScheme.outline,
                            foreground: colorScheme.onSurface,
                          ),
                        Expanded(
                          child: Stack(
                            children: [
                              InAppWebView(
                                webViewEnvironment: _webViewEnvironment,
                                initialUrlRequest: URLRequest(
                                  url: WebUri(widget.profile.baseUrl),
                                ),
                                initialSettings: InAppWebViewSettings(
                                  useShouldOverrideUrlLoading: true,
                                  javaScriptEnabled: true,
                                  domStorageEnabled: true,
                                ),
                                initialUserScripts:
                                    UnmodifiableListView<UserScript>([
                                      UserScript(
                                        source: userScript,
                                        injectionTime: UserScriptInjectionTime
                                            .AT_DOCUMENT_START,
                                      ),
                                      if (isReleaseInstance)
                                        UserScript(
                                          source: _webUiDisableUpdateBridge,
                                          injectionTime: UserScriptInjectionTime
                                              .AT_DOCUMENT_END,
                                        ),
                                    ]),
                                onWebViewCreated: (controller) {
                                  _controller = controller;
                                  controller.addJavaScriptHandler(
                                    handlerName: 'olivosLogout',
                                    callback: (args) {
                                      _handleWebUiLogout();
                                      return null;
                                    },
                                  );
                                  controller.addJavaScriptHandler(
                                    handlerName: 'olivosThemeChanged',
                                    callback: (args) {
                                      final payload = args.isNotEmpty
                                          ? args.first
                                          : null;
                                      if (payload is Map) {
                                        _syncThemeFromWebUi(payload);
                                      } else if (payload is String) {
                                        _syncThemeFromWebUi({'theme': payload});
                                      }
                                      return null;
                                    },
                                  );
                                  if (_diagnosticsEnabled) {
                                    controller.addJavaScriptHandler(
                                      handlerName: 'olivosFps',
                                      callback: (args) {
                                        _onWebFps(
                                          args.isNotEmpty ? args.first : null,
                                        );
                                        return null;
                                      },
                                    );
                                  }
                                },
                                onLoadStart: (controller, url) {
                                  if (_loadError != null) {
                                    setState(() => _loadError = null);
                                  }
                                },
                                onLoadStop: (controller, url) {
                                  _progress.value = 1;
                                  if (_loadError != null) {
                                    setState(() => _loadError = null);
                                  }
                                  controller.evaluateJavascript(
                                    source: _webUiLogoutBridge,
                                  );
                                  controller.evaluateJavascript(
                                    source: _webUiThemeBridge,
                                  );
                                  if (isReleaseInstance) {
                                    controller.evaluateJavascript(
                                      source: _webUiDisableUpdateBridge,
                                    );
                                  }
                                  if (_diagnosticsEnabled) {
                                    controller.evaluateJavascript(
                                      source: _webUiFpsBridge,
                                    );
                                  }
                                },
                                onProgressChanged: (controller, progress) {
                                  _progress.value = progress / 100;
                                },
                                onReceivedError: (controller, request, error) {
                                  if (request.isForMainFrame ?? false) {
                                    final suppressUntil =
                                        _suppressLoadErrorUntil;
                                    if (suppressUntil != null &&
                                        DateTime.now().isBefore(
                                          suppressUntil,
                                        )) {
                                      _suppressLoadErrorUntil = null;
                                      return;
                                    }
                                    setState(() {
                                      _loadError = error.description;
                                    });
                                  }
                                },
                                shouldOverrideUrlLoading: _handleNavigation,
                                onLaunchingExternalUriScheme:
                                    _handleExternalUriScheme,
                                onCreateWindow: _handleCreateWindow,
                              ),
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: ValueListenableBuilder<double>(
                                  valueListenable: _progress,
                                  builder: (context, progress, _) {
                                    if (progress <= 0 || progress >= 1) {
                                      return const SizedBox.shrink();
                                    }
                                    return LinearProgressIndicator(
                                      value: progress,
                                      minHeight: 2,
                                      backgroundColor:
                                          colorScheme.outlineVariant,
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    Positioned(
                      top: 8,
                      right: 0,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if (_diagnosticsEnabled) ...[
                            _WebViewDiagnostics(
                              webFps: _webFps,
                              uiFps: _uiFps,
                              monitorHz: _monitorHz,
                            ),
                            const SizedBox(width: 8),
                          ],
                          _OverlayControls(
                            onBack: _handleBack,
                            onRefresh: () => _controller?.reload(),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _WebViewDiagnostics extends StatelessWidget {
  const _WebViewDiagnostics({
    required this.webFps,
    required this.uiFps,
    required this.monitorHz,
  });

  final double? webFps;
  final double? uiFps;
  final int? monitorHz;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final web = webFps?.toStringAsFixed(0) ?? '--';
    final ui = uiFps?.toStringAsFixed(0) ?? '--';
    final hz = monitorHz?.toString() ?? '--';
    return Material(
      key: const Key('webview-easter-egg-diagnostics'),
      color: scheme.surface.withValues(alpha: 0.94),
      elevation: 1,
      shadowColor: theme.shadowColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Text(
          'WEB $web  UI $ui  HZ $hz',
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _OverlayControls extends StatefulWidget {
  const _OverlayControls({required this.onBack, required this.onRefresh});

  final VoidCallback onBack;
  final VoidCallback onRefresh;

  @override
  State<_OverlayControls> createState() => _OverlayControlsState();
}

class _OverlayControlsState extends State<_OverlayControls> {
  static const _collapseDelay = Duration(seconds: 5);
  static const _expandedGap = 8.0;

  bool _expanded = false;
  Timer? _collapseTimer;

  @override
  void dispose() {
    _collapseTimer?.cancel();
    super.dispose();
  }

  void _expand() {
    _collapseTimer?.cancel();
    if (!_expanded) {
      setState(() => _expanded = true);
    }
    _collapseTimer = Timer(_collapseDelay, () {
      if (mounted) {
        setState(() => _expanded = false);
      }
    });
  }

  void _run(VoidCallback action) {
    _collapseTimer?.cancel();
    action();
    if (mounted) {
      setState(() => _expanded = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.only(right: _expanded ? _expandedGap : 0),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: Alignment.centerRight,
        child: _expanded
            ? Material(
                color: scheme.surface.withValues(alpha: 0.94),
                elevation: 1,
                shadowColor: theme.shadowColor,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(color: scheme.outlineVariant),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: l10n.back,
                      onPressed: () => _run(widget.onBack),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                      icon: const Icon(Icons.arrow_back, size: 20),
                    ),
                    Container(
                      width: 1,
                      height: 18,
                      color: scheme.outlineVariant,
                    ),
                    IconButton(
                      tooltip: l10n.refresh,
                      onPressed: () => _run(widget.onRefresh),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                      icon: const Icon(Icons.refresh, size: 20),
                    ),
                  ],
                ),
              )
            : Tooltip(
                message: l10n.showWebViewControls,
                child: Material(
                  color: scheme.surface.withValues(alpha: 0.88),
                  elevation: 1,
                  shadowColor: theme.shadowColor,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(8),
                    ),
                    side: BorderSide(color: scheme.outlineVariant),
                  ),
                  child: InkWell(
                    onTap: _expand,
                    child: SizedBox(
                      width: 24,
                      height: 44,
                      child: Icon(
                        Icons.chevron_left,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.message,
    required this.icon,
    required this.background,
    required this.border,
    required this.foreground,
  });

  final String message;
  final IconData icon;
  final Color background;
  final Color border;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: foreground),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}
