import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/data/keep_alive_service.dart';
import 'package:olivos_companion/data/settings_store.dart';
import 'package:olivos_companion/features/settings/keep_alive_dialog.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/keep_alive_settings.dart';
import 'package:olivos_companion/models/keep_alive_state.dart';
import 'package:olivos_companion/state/theme_mode_provider.dart';

KeepAliveState _state({
  bool battery = true,
  bool autostart = false,
  bool autostartDetectable = true,
  bool background = false,
  bool backgroundDetectable = false,
  bool notifications = true,
}) {
  return KeepAliveState(
    battery: KeepAliveFlag(on: battery, detectable: true),
    autostart: KeepAliveFlag(on: autostart, detectable: autostartDetectable),
    background: KeepAliveFlag(on: background, detectable: backgroundDetectable),
    notifications: KeepAliveFlag(on: notifications, detectable: true),
  );
}

class _FakeKeepAliveService implements KeepAliveService {
  _FakeKeepAliveService(this.state);

  KeepAliveState state;
  final List<String> opened = [];
  int permissionRequests = 0;
  void Function()? handler;

  @override
  Future<KeepAliveState> getState() async => state;

  @override
  Future<bool> openItem(String id) async {
    opened.add(id);
    return true;
  }

  @override
  Future<bool> requestNotificationPermission() async {
    permissionRequests++;
    state = KeepAliveState(
      battery: state.battery,
      autostart: state.autostart,
      background: state.background,
      notifications: const KeepAliveFlag(on: true, detectable: true),
    );
    return true;
  }

  @override
  Future<bool> takePendingOpenKeepAlive() async => false;

  @override
  void setOpenHandler(void Function()? handler) {
    this.handler = handler;
  }
}

class _FakeSettingsStore extends SettingsStore {
  _FakeSettingsStore({this.failSave = false});

  bool dontAsk = false;
  final bool failSave;

  @override
  Future<KeepAliveSettings> loadKeepAliveSettings() async =>
      KeepAliveSettings(dontAsk: dontAsk);

  @override
  Future<void> saveKeepAliveDontAsk(bool dontAsk) async {
    if (failSave) throw StateError('disk full');
    this.dontAsk = dontAsk;
  }
}

Future<void> _openDialog(
  WidgetTester tester, {
  required _FakeKeepAliveService service,
  required _FakeSettingsStore settings,
  bool guidedPrompt = false,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keepAliveServiceProvider.overrideWithValue(service),
        settingsStoreProvider.overrideWithValue(settings),
      ],
      child: MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: [
          ...GlobalMaterialLocalizations.delegates,
          AppLocalizations.delegate,
        ],
        theme: buildOlivOSTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const Key('open-keep-alive'),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => KeepAliveDialog(guidedPrompt: guidedPrompt),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open-keep-alive')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('显示四项状态与说明，点击未开启项跳转且已开启项不可点', (tester) async {
    final service = _FakeKeepAliveService(_state());
    final settings = _FakeSettingsStore();
    await _openDialog(tester, service: service, settings: settings);

    expect(find.text('后台保活'), findsOneWidget);
    expect(find.text('忽略电池优化'), findsOneWidget);
    expect(find.text('允许自启动'), findsOneWidget);
    expect(find.text('后台运行（无限制）'), findsOneWidget);
    expect(find.text('允许通知'), findsOneWidget);
    expect(find.text('已开启'), findsNWidgets(2));
    expect(find.text('点击去系统设置开启'), findsOneWidget);
    expect(find.text('无法自动检测，点击去系统设置确认'), findsOneWidget);
    expect(find.text('请在最近任务中下拉锁定本应用。这项无法自动检测。'), findsOneWidget);

    await tester.tap(find.byKey(const Key('keep-alive-battery')));
    await tester.pump();
    expect(service.opened, isEmpty);

    await tester.tap(find.byKey(const Key('keep-alive-autostart')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('keep-alive-background')));
    await tester.pump();
    expect(service.opened, ['autostart', 'background']);

    service.state = _state(autostart: true, background: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已开启'), findsNWidgets(4));
  });

  testWidgets('自动引导模式全部开启时自动关闭，手动模式不自动关闭', (tester) async {
    final service = _FakeKeepAliveService(
      _state(autostart: true, background: true),
    );
    final settings = _FakeSettingsStore();
    await _openDialog(
      tester,
      service: service,
      settings: settings,
      guidedPrompt: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsNothing);

    final manualService = _FakeKeepAliveService(
      _state(autostart: true, background: true),
    );
    await _openDialog(
      tester,
      service: manualService,
      settings: settings,
      guidedPrompt: false,
    );
    await tester.pumpAndSettle();
    expect(find.text('后台保活'), findsOneWidget);
  });

  testWidgets('不再提示保存成功并关闭，保存失败显示错误并保持打开', (tester) async {
    final service = _FakeKeepAliveService(_state());
    final failing = _FakeSettingsStore(failSave: true);
    await _openDialog(
      tester,
      service: service,
      settings: failing,
      guidedPrompt: true,
    );
    await tester.tap(find.byKey(const Key('keep-alive-dont-ask')));
    await tester.pumpAndSettle();
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(find.text('后台保活'), findsOneWidget);
    await tester.tap(find.byKey(const Key('keep-alive-done')));
    await tester.pumpAndSettle();

    final settings = _FakeSettingsStore();
    await _openDialog(
      tester,
      service: service,
      settings: settings,
      guidedPrompt: true,
    );
    await tester.tap(find.byKey(const Key('keep-alive-dont-ask')));
    await tester.pumpAndSettle();
    expect(settings.dontAsk, isTrue);
    expect(find.text('后台保活'), findsNothing);
  });

  testWidgets('允许通知未开启时点击请求权限并刷新状态', (tester) async {
    final service = _FakeKeepAliveService(_state(notifications: false));
    final settings = _FakeSettingsStore();
    await _openDialog(tester, service: service, settings: settings);
    expect(find.text('点击请求通知权限'), findsOneWidget);

    await tester.tap(find.byKey(const Key('keep-alive-notifications')));
    await tester.pumpAndSettle();
    expect(service.permissionRequests, 1);
    expect(find.text('点击请求通知权限'), findsNothing);
    final tile = tester.widget<SwitchListTile>(
      find.byKey(const Key('keep-alive-notifications')),
    );
    expect(tile.value, isTrue);
    expect(tile.onChanged, isNull);
  });
}
