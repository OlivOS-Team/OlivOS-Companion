import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/keep_alive_service.dart';

const _channel = MethodChannel('olivos_companion/keep_alive');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'getState':
              return <String, Object?>{
                'battery': false,
                'autostart': true,
                'autostartDetectable': true,
                'background': false,
                'backgroundDetectable': true,
                'notificationsEnabled': false,
              };
            case 'openItem':
              return true;
            case 'requestNotificationPermission':
              return true;
            case 'takePendingOpenKeepAlive':
              return true;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  test('读取状态、跳转项、请求通知权限与消费待处理打开请求', () async {
    final service = AndroidKeepAliveService();
    final state = await service.getState();
    expect(state.battery.on, isFalse);
    expect(state.autostart.on, isTrue);
    expect(state.background.on, isFalse);
    expect(state.notifications.on, isFalse);

    expect(await service.openItem('battery'), isTrue);
    expect(await service.requestNotificationPermission(), isTrue);
    expect(await service.takePendingOpenKeepAlive(), isTrue);

    expect(calls.map((call) => call.method).toList(), [
      'getState',
      'openItem',
      'requestNotificationPermission',
      'takePendingOpenKeepAlive',
    ]);
    expect(Map<String, dynamic>.from(calls[1].arguments as Map), {
      'id': 'battery',
    });
  });

  test('原生热启动事件触发打开保活设置回调', () async {
    final service = AndroidKeepAliveService();
    var opened = 0;
    service.setOpenHandler(() => opened++);
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('openKeepAliveSettings'),
          ),
          (_) {},
        );
    expect(opened, 1);
    service.setOpenHandler(null);
  });
}
