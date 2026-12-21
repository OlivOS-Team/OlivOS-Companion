import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/features/local/android_local_instance_switch.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/instance_profile.dart';

InstanceProfile _profile(String id, String name) {
  return InstanceProfile(id: id, name: name, baseUrl: 'http://127.0.0.1:20480');
}

AndroidLocalInstanceSwitchDeps _deps({
  bool androidRuntime = true,
  Future<void> Function()? waitForRestore,
  Map<String, LocalInstanceState> Function()? readStates,
  List<InstanceProfile> Function()? readProfiles,
  Future<void> Function(String instanceId)? stopInstance,
  Future<bool?> Function(String currentName, String targetName)? confirmSwitch,
  void Function(String message)? showMessage,
}) {
  return AndroidLocalInstanceSwitchDeps(
    androidRuntime: androidRuntime,
    waitForRestore: waitForRestore ?? () async {},
    readStates: readStates ?? () => const {},
    readProfiles: readProfiles ?? () => const [],
    stopInstance: stopInstance ?? (_) async {},
    confirmSwitch: confirmSwitch ?? (_, _) async => true,
    showMessage: showMessage ?? (_) {},
    targetTransitioningMessage: () => 'target-transitioning',
    busyMessage: () => 'busy',
    stopFailedMessage: (error) => 'stop-failed:$error',
  );
}

void main() {
  test('目标实例过渡中判定为 targetTransitioning', () {
    final result = evaluateAndroidLocalInstanceSwitch(
      targetInstanceId: 'a',
      states: const {
        'a': LocalInstanceState(status: LocalInstanceStateStatus.starting),
      },
    );
    expect(result.gate, AndroidLocalSwitchGate.targetTransitioning);
  });

  test('其它实例过渡中判定为 busy，优先级高于运行中确认', () {
    final result = evaluateAndroidLocalInstanceSwitch(
      targetInstanceId: 'a',
      states: const {
        'b': LocalInstanceState(status: LocalInstanceStateStatus.stopping),
        'c': LocalInstanceState(status: LocalInstanceStateStatus.running),
      },
    );
    expect(result.gate, AndroidLocalSwitchGate.busy);
  });

  test('其它实例运行中需要确认并返回活动实例 id', () {
    final result = evaluateAndroidLocalInstanceSwitch(
      targetInstanceId: 'a',
      states: const {
        'b': LocalInstanceState(status: LocalInstanceStateStatus.running),
      },
    );
    expect(result.gate, AndroidLocalSwitchGate.needsConfirmation);
    expect(result.activeInstanceId, 'b');
  });

  test('没有活动实例时直接放行', () {
    final result = evaluateAndroidLocalInstanceSwitch(
      targetInstanceId: 'a',
      states: const {
        'b': LocalInstanceState(status: LocalInstanceStateStatus.stopped),
      },
    );
    expect(result.gate, AndroidLocalSwitchGate.proceed);
  });

  test('非 Android 平台直接放行且不等待恢复', () async {
    var waited = false;
    final proceed = await runAndroidLocalInstanceSwitch(
      _deps(androidRuntime: false, waitForRestore: () async => waited = true),
      _profile('a', '目标'),
    );
    expect(proceed, isTrue);
    expect(waited, isFalse);
  });

  test('确认后按先等待恢复、再确认、最后停止当前实例的顺序执行', () async {
    final events = <String>[];
    final restore = Completer<void>();
    final proceedFuture = runAndroidLocalInstanceSwitch(
      _deps(
        waitForRestore: () {
          events.add('wait');
          return restore.future;
        },
        readStates: () => const {
          'current': LocalInstanceState(
            status: LocalInstanceStateStatus.running,
          ),
        },
        readProfiles: () => [
          _profile('current', '当前实例'),
          _profile('target', '目标实例'),
        ],
        confirmSwitch: (current, target) async {
          events.add('confirm:$current->$target');
          return true;
        },
        stopInstance: (id) async {
          events.add('stop:$id');
        },
      ),
      _profile('target', '目标实例'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(events, ['wait']);
    restore.complete();
    expect(await proceedFuture, isTrue);
    expect(events, ['wait', 'confirm:当前实例->目标实例', 'stop:current']);
  });

  test('取消切换或停止失败时不继续启动目标并显示提示', () async {
    var stopped = false;
    final messages = <String>[];
    final cancelled = await runAndroidLocalInstanceSwitch(
      _deps(
        readStates: () => const {
          'current': LocalInstanceState(
            status: LocalInstanceStateStatus.running,
          ),
        },
        confirmSwitch: (_, _) async => false,
        stopInstance: (_) async => stopped = true,
        showMessage: messages.add,
      ),
      _profile('target', '目标实例'),
    );
    expect(cancelled, isFalse);
    expect(stopped, isFalse);
    expect(messages, isEmpty);

    final failed = await runAndroidLocalInstanceSwitch(
      _deps(
        readStates: () => const {
          'current': LocalInstanceState(
            status: LocalInstanceStateStatus.running,
          ),
        },
        confirmSwitch: (_, _) async => true,
        stopInstance: (_) async => throw StateError('boom'),
        showMessage: messages.add,
      ),
      _profile('target', '目标实例'),
    );
    expect(failed, isFalse);
    expect(messages, ['stop-failed:Bad state: boom']);
  });

  test('活动实例缺少配置名称时回退使用实例 ID', () async {
    String? shownCurrent;
    final proceed = await runAndroidLocalInstanceSwitch(
      _deps(
        readStates: () => const {
          'current-id': LocalInstanceState(
            status: LocalInstanceStateStatus.running,
          ),
        },
        readProfiles: () => [_profile('target', '目标实例')],
        confirmSwitch: (current, _) async {
          shownCurrent = current;
          return true;
        },
      ),
      _profile('target', '目标实例'),
    );
    expect(proceed, isTrue);
    expect(shownCurrent, 'current-id');
  });

  testWidgets('切换确认弹窗显示标题、正文与按钮并返回确认结果', (tester) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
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
                key: const Key('open-switch-dialog'),
                onPressed: () async {
                  result = await showDialog<bool>(
                    context: context,
                    builder: (_) => const AndroidLocalSwitchConfirmDialog(
                      currentName: '实例甲',
                      targetName: '实例乙',
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('open-switch-dialog')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('android-local-switch-dialog')),
      findsOneWidget,
    );
    expect(find.text('切换本地实例'), findsOneWidget);
    expect(find.textContaining('实例甲'), findsOneWidget);
    expect(find.textContaining('实例乙'), findsOneWidget);
    expect(find.text('停止并启动'), findsOneWidget);
    await tester.tap(find.byKey(const Key('android-local-switch-cancel')));
    await tester.pumpAndSettle();
    expect(result, isFalse);

    await tester.tap(find.byKey(const Key('open-switch-dialog')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('android-local-switch-confirm')));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });
}
