import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/data/settings_store.dart';

void main() {
  test('keepAlive.dontAsk 默认 false，保存后读取 true 且不影响其他设置', () async {
    final directory = await Directory.systemTemp.createTemp('olivos-settings-');
    addTearDown(() => directory.delete(recursive: true));

    final store = SettingsStore(dataDirectory: directory);
    expect((await store.loadKeepAliveSettings()).dontAsk, isFalse);

    await store.saveThemeMode(ThemeMode.dark);
    await store.saveKeepAliveDontAsk(true);

    expect((await store.loadKeepAliveSettings()).dontAsk, isTrue);
    expect(await store.loadThemeMode(), ThemeMode.dark);
  });
}
