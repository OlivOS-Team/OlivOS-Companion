import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/models/keep_alive_state.dart';

KeepAliveState _state({
  bool battery = true,
  bool autostart = true,
  bool autostartDetectable = true,
  bool background = true,
  bool backgroundDetectable = true,
  bool notifications = true,
}) {
  return KeepAliveState(
    battery: KeepAliveFlag(on: battery, detectable: true),
    autostart: KeepAliveFlag(on: autostart, detectable: autostartDetectable),
    background: KeepAliveFlag(on: background, detectable: backgroundDetectable),
    notifications: KeepAliveFlag(on: notifications, detectable: true),
  );
}

void main() {
  test('电池优化未开启时需要提示', () {
    expect(_state(battery: false).needsPrompt, isTrue);
  });

  test('可检测的自启动未开启时需要提示', () {
    expect(
      _state(autostart: false, autostartDetectable: true).needsPrompt,
      isTrue,
    );
  });

  test('可检测的后台运行未开启时需要提示', () {
    expect(
      _state(background: false, backgroundDetectable: true).needsPrompt,
      isTrue,
    );
  });

  test('不可检测项不参与自动提示', () {
    expect(
      _state(
        autostart: false,
        autostartDetectable: false,
        background: false,
        backgroundDetectable: false,
      ).needsPrompt,
      isFalse,
    );
  });

  test('全部可检测项已开启时不提示', () {
    expect(_state().needsPrompt, isFalse);
  });

  test('fromMap 解析原生字段并对缺失或异常值保守处理', () {
    final parsed = KeepAliveState.fromMap({
      'battery': true,
      'autostart': 1,
      'autostartDetectable': false,
      'background': true,
      'backgroundDetectable': true,
      'notificationsEnabled': false,
    });
    expect(parsed.battery.on, isTrue);
    expect(parsed.autostart.on, isFalse);
    expect(parsed.autostart.detectable, isFalse);
    expect(parsed.background.on, isTrue);
    expect(parsed.background.detectable, isTrue);
    expect(parsed.notifications.on, isFalse);

    final missing = KeepAliveState.fromMap(const {});
    expect(missing.battery.on, isFalse);
    expect(missing.autostart.detectable, isFalse);
    expect(missing.background.detectable, isFalse);
    expect(missing.notifications.on, isTrue);
  });
}
