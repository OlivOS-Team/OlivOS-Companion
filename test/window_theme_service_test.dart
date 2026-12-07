import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/window_theme_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('olivos_companion/window');

  setUp(() {
    WindowThemeService.debugReset();
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    WindowThemeService.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('读取窗口所在显示器的刷新率', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getRefreshRate');
          return 120;
        });

    expect(await WindowThemeService.refreshRate(), 120);
  });

  test('无效刷新率返回 null', () async {
    for (final value in [null, 0, 1]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => value);

      expect(await WindowThemeService.refreshRate(), isNull);
    }
  });

  test('原生通道异常返回 null', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'unavailable');
        });

    expect(await WindowThemeService.refreshRate(), isNull);
  });

  test('平台未实现时返回 null', () async {
    expect(await WindowThemeService.refreshRate(), isNull);
  });

  test('设置并清除标题栏主题色', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });

    final owner = Object();
    await WindowThemeService.setTitleBarAccent(
      owner: owner,
      color: 0x00A0EA,
      textColor: 0xFFFFFF,
      dark: false,
    );
    await WindowThemeService.clearTitleBarAccent(owner: owner);

    expect(calls.map((call) => call.method), [
      'setTitleBarAccent',
      'clearTitleBarAccent',
    ]);
    expect(calls.first.arguments, {
      'color': 0x00A0EA,
      'textColor': 0xFFFFFF,
      'dark': false,
    });
  });

  test('旧 WebView 不能清掉新 WebView 的主题色', () async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });

    final oldOwner = Object();
    final newOwner = Object();
    await WindowThemeService.setTitleBarAccent(
      owner: oldOwner,
      color: 0x00A0EA,
      textColor: 0xFFFFFF,
      dark: false,
    );
    await WindowThemeService.setTitleBarAccent(
      owner: newOwner,
      color: 0x001722,
      textColor: 0xFFFFFF,
      dark: true,
    );
    await WindowThemeService.clearTitleBarAccent(owner: oldOwner);
    expect(calls.where((method) => method == 'clearTitleBarAccent'), isEmpty);

    await WindowThemeService.clearTitleBarAccent(owner: newOwner);
    expect(
      calls.where((method) => method == 'clearTitleBarAccent'),
      hasLength(1),
    );
  });

  test('Linux 不发送标题栏颜色通道', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });

    await WindowThemeService.setTitleBarAccent(
      owner: Object(),
      color: 0x00A0EA,
      textColor: 0xFFFFFF,
      dark: false,
    );

    expect(calls, isEmpty);
  });
}
