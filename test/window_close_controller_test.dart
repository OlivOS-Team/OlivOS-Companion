import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/window_close_controller.dart';
import 'package:olivos_companion/models/general_settings.dart';

class _Harness {
  _Harness({
    this.count = 1,
    this.tray = true,
    this.trayAfterAcquire,
    this.settings = const GeneralSettings(),
    this.promptResult,
  });

  int count;
  bool tray;
  final bool? trayAfterAcquire;
  GeneralSettings settings;
  final LastWindowCloseResult? promptResult;

  int acquireCalls = 0;
  int promptCalls = 0;
  int closeWindowCalls = 0;
  int hideWindowCalls = 0;
  int exitAppCalls = 0;
  final savedSettings = <GeneralSettings>[];

  late final WindowCloseController controller = WindowCloseController(
    windowCount: () async => count,
    acquireTray: () async {
      acquireCalls++;
      if (trayAfterAcquire != null) tray = trayAfterAcquire!;
    },
    trayAvailable: () => tray,
    loadSettings: () async => settings,
    saveSettings: (value) async {
      savedSettings.add(value);
      settings = value;
    },
    prompt: () async {
      promptCalls++;
      return promptResult;
    },
    closeWindow: () async => closeWindowCalls++,
    hideWindow: () async => hideWindowCalls++,
    exitApp: () async => exitAppCalls++,
  );
}

void main() {
  test('多窗口时关闭任意窗口只关闭该窗口，不停止实例也不询问', () async {
    final harness = _Harness(count: 2, tray: true);

    await harness.controller.handleCloseRequested();

    expect(harness.closeWindowCalls, 1);
    expect(harness.promptCalls, 0);
    expect(harness.hideWindowCalls, 0);
    expect(harness.exitAppCalls, 0);
    expect(harness.acquireCalls, 0);
  });

  test('最后一个窗口且托盘不可用时直接退出', () async {
    final harness = _Harness(count: 1, tray: false);

    await harness.controller.handleCloseRequested();

    expect(harness.acquireCalls, 1);
    expect(harness.exitAppCalls, 1);
    expect(harness.promptCalls, 0);
    expect(harness.hideWindowCalls, 0);
    expect(harness.closeWindowCalls, 0);
  });

  test('最后一个窗口重试取得托盘后遵循设置直接最小化', () async {
    final harness = _Harness(
      count: 1,
      tray: false,
      trayAfterAcquire: true,
      settings: const GeneralSettings(
        askOnLastWindowClose: false,
        closeLastWindowAction: CloseLastWindowAction.minimizeToTray,
      ),
    );

    await harness.controller.handleCloseRequested();

    expect(harness.acquireCalls, 1);
    expect(harness.promptCalls, 0);
    expect(harness.hideWindowCalls, 1);
    expect(harness.exitAppCalls, 0);
  });

  test('最后一个窗口且关闭询问开启时执行询问结果', () async {
    final harness = _Harness(
      count: 1,
      tray: true,
      promptResult: const LastWindowCloseResult(
        action: CloseLastWindowAction.minimizeToTray,
        dontAskAgain: false,
      ),
    );

    await harness.controller.handleCloseRequested();

    expect(harness.promptCalls, 1);
    expect(harness.hideWindowCalls, 1);
    expect(harness.exitAppCalls, 0);
    expect(harness.savedSettings, isEmpty);
  });

  test('询问时勾选不再询问会保存选择并在下次直接执行', () async {
    final harness = _Harness(
      count: 1,
      tray: true,
      promptResult: const LastWindowCloseResult(
        action: CloseLastWindowAction.exit,
        dontAskAgain: true,
      ),
    );

    await harness.controller.handleCloseRequested();

    expect(harness.exitAppCalls, 1);
    expect(harness.savedSettings, hasLength(1));
    expect(harness.savedSettings.single.askOnLastWindowClose, isFalse);
    expect(
      harness.savedSettings.single.closeLastWindowAction,
      CloseLastWindowAction.exit,
    );

    final next = _Harness(
      count: 1,
      tray: true,
      settings: harness.settings,
      promptResult: const LastWindowCloseResult(
        action: CloseLastWindowAction.minimizeToTray,
        dontAskAgain: false,
      ),
    );
    await next.controller.handleCloseRequested();
    expect(next.promptCalls, 0);
    expect(next.exitAppCalls, 1);
    expect(next.savedSettings, isEmpty);
  });

  test('不询问且设置退出时直接退出，不询问且设置最小化时隐藏', () async {
    final exitHarness = _Harness(
      count: 1,
      tray: true,
      settings: const GeneralSettings(
        askOnLastWindowClose: false,
        closeLastWindowAction: CloseLastWindowAction.exit,
      ),
    );
    await exitHarness.controller.handleCloseRequested();
    expect(exitHarness.promptCalls, 0);
    expect(exitHarness.exitAppCalls, 1);

    final minimizeHarness = _Harness(
      count: 1,
      tray: true,
      settings: const GeneralSettings(
        askOnLastWindowClose: false,
        closeLastWindowAction: CloseLastWindowAction.minimizeToTray,
      ),
    );
    await minimizeHarness.controller.handleCloseRequested();
    expect(minimizeHarness.promptCalls, 0);
    expect(minimizeHarness.hideWindowCalls, 1);
  });

  test('询问取消时不执行任何操作也不改设置', () async {
    final harness = _Harness(count: 1, tray: true, promptResult: null);

    await harness.controller.handleCloseRequested();

    expect(harness.promptCalls, 1);
    expect(harness.exitAppCalls, 0);
    expect(harness.hideWindowCalls, 0);
    expect(harness.closeWindowCalls, 0);
    expect(harness.savedSettings, isEmpty);
  });

  test('decideWindowClose 覆盖各策略分支', () {
    expect(
      decideWindowClose(
        windowCount: 2,
        trayAvailable: false,
        settings: const GeneralSettings(),
      ),
      WindowCloseDecision.closeWindowOnly,
    );
    expect(
      decideWindowClose(
        windowCount: 1,
        trayAvailable: false,
        settings: const GeneralSettings(askOnLastWindowClose: true),
      ),
      WindowCloseDecision.exitApp,
    );
    expect(
      decideWindowClose(
        windowCount: 1,
        trayAvailable: true,
        settings: const GeneralSettings(askOnLastWindowClose: true),
      ),
      WindowCloseDecision.promptLastWindow,
    );
    expect(
      decideWindowClose(
        windowCount: 1,
        trayAvailable: true,
        settings: const GeneralSettings(
          askOnLastWindowClose: false,
          closeLastWindowAction: CloseLastWindowAction.exit,
        ),
      ),
      WindowCloseDecision.exitApp,
    );
    expect(
      decideWindowClose(
        windowCount: 1,
        trayAvailable: true,
        settings: const GeneralSettings(
          askOnLastWindowClose: false,
          closeLastWindowAction: CloseLastWindowAction.minimizeToTray,
        ),
      ),
      WindowCloseDecision.minimizeToTray,
    );
  });
}
