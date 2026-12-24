import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/local_instance_paths.dart';
import 'package:olivos_companion/data/local_webui_config.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:path/path.dart' as p;

LocalInstancePaths _paths(Directory temp) {
  return LocalInstancePaths(
    LocalInstanceConfig(
      tag: '1.0.8-beta.10',
      sourceDir: '/src',
      instanceDir: p.join(temp.path, 'instance'),
      port: 20480,
    ),
  );
}

Future<void> _writeJson(String path, Map<String, dynamic> data) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(jsonEncode(data));
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('olivos-webui-config-');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('缺少配置文件时返回 OlivOS 默认 WebUI 地址', () async {
    final config = await const LocalWebUiConfigStore().read(_paths(temp));
    expect(config.host, '127.0.0.1');
    expect(config.port, 20480);
    expect(config.hasExplicitHost, isFalse);
    expect(config.hasExplicitPort, isFalse);
  });

  test('读取 basic.json 与 config.json 的 WebUI 配置且 config 优先', () async {
    final paths = _paths(temp);
    await _writeJson(paths.basicConfPath, <String, dynamic>{
      'models': <String, dynamic>{
        'OlivOS_webUI': <String, dynamic>{
          'server': <String, dynamic>{'host': '0.0.0.0', 'port': 20500},
        },
      },
    });
    await _writeJson(paths.patchConfPath, <String, dynamic>{
      'models': <String, dynamic>{
        'OlivOS_webUI': <String, dynamic>{
          'server': <String, dynamic>{'port': 20501},
        },
      },
    });
    final config = await const LocalWebUiConfigStore().read(paths);
    expect(config.host, '0.0.0.0');
    expect(config.port, 20501);
    expect(config.hasExplicitHost, isTrue);
    expect(config.hasExplicitPort, isTrue);
  });

  test('识别不同名称的 webUI 模型类型配置', () async {
    final paths = _paths(temp);
    await _writeJson(paths.patchConfPath, <String, dynamic>{
      'models': <String, dynamic>{
        'CustomWebUI': <String, dynamic>{
          'type': 'webUI',
          'server': <String, dynamic>{'host': '127.0.0.1', 'port': 20510},
        },
      },
    });
    final config = await const LocalWebUiConfigStore().read(paths);
    expect(config.port, 20510);
  });

  test('writePort 仅更新 config.json 端口并保留其他字段与 basic.json', () async {
    final paths = _paths(temp);
    await _writeJson(paths.basicConfPath, <String, dynamic>{
      'models': <String, dynamic>{
        'OlivOS_webUI': <String, dynamic>{
          'server': <String, dynamic>{'host': '0.0.0.0', 'port': 20500},
        },
      },
    });
    final originalConfig = <String, dynamic>{
      'system': <String, dynamic>{'name': '我的 OlivOS'},
      'models': <String, dynamic>{
        'OlivOS_webUI': <String, dynamic>{
          'server': <String, dynamic>{
            'host': '0.0.0.0',
            'port': 20500,
            'buffer_limit': 999,
          },
        },
        'OlivOS_update_check': <String, dynamic>{'enable': false},
      },
      'customKey': <String, dynamic>{'keep': true},
    };
    await _writeJson(paths.patchConfPath, originalConfig);
    final basicBefore = await File(paths.basicConfPath).readAsString();

    await const LocalWebUiConfigStore().writePort(paths, 20600);

    final raw = jsonDecode(
      await File(paths.patchConfPath).readAsString(),
    ) as Map<String, dynamic>;
    final webUi = (raw['models'] as Map)['OlivOS_webUI'] as Map;
    final server = webUi['server'] as Map;
    expect(server['port'], 20600);
    expect(server['host'], '0.0.0.0');
    expect(server['buffer_limit'], 999);
    expect((raw['models'] as Map)['OlivOS_update_check'], {'enable': false});
    expect(raw['customKey'], {'keep': true});
    expect((raw['system'] as Map)['name'], '我的 OlivOS');
    expect(await File(paths.basicConfPath).readAsString(), basicBefore);

    final read = await const LocalWebUiConfigStore().read(paths);
    expect(read.host, '0.0.0.0');
    expect(read.port, 20600);
  });

  test('writePort 在 config.json 不存在时创建最小配置', () async {
    final paths = _paths(temp);
    await const LocalWebUiConfigStore().writePort(paths, 20481);
    final raw = jsonDecode(
      await File(paths.patchConfPath).readAsString(),
    ) as Map<String, dynamic>;
    expect((raw['system'] as Map)['name'], 'OlivOS');
    final server =
        (((raw['models'] as Map)['OlivOS_webUI'] as Map)['server'] as Map);
    expect(server['port'], 20481);
    expect(await File(paths.basicConfPath).exists(), isFalse);
  });

  test('writeLanguage 写入 system.language 并保留其他配置', () async {
    final paths = _paths(temp);
    await _writeJson(paths.patchConfPath, <String, dynamic>{
      'system': <String, dynamic>{'name': '我的 OlivOS'},
      'models': <String, dynamic>{'x': 1},
    });
    await const LocalWebUiConfigStore().writeLanguage(paths, 'en-US');
    final raw = jsonDecode(
      await File(paths.patchConfPath).readAsString(),
    ) as Map<String, dynamic>;
    expect((raw['system'] as Map)['name'], '我的 OlivOS');
    expect((raw['system'] as Map)['language'], 'en-US');
    expect((raw['models'] as Map)['x'], 1);
  });

  test('writeLanguage 在 config.json 不存在时创建最小配置', () async {
    final paths = _paths(temp);
    await const LocalWebUiConfigStore().writeLanguage(paths, 'zh-CN');
    final raw = jsonDecode(
      await File(paths.patchConfPath).readAsString(),
    ) as Map<String, dynamic>;
    expect((raw['system'] as Map)['name'], 'OlivOS');
    expect((raw['system'] as Map)['language'], 'zh-CN');
    expect(await File(paths.basicConfPath).exists(), isFalse);
  });

  test('检测被占用端口与跳过排除端口', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final occupiedPort = occupied.port;
    try {
      expect(await isHostPortAvailable('127.0.0.1', occupiedPort), isFalse);
      expect(await isHostPortAvailable('localhost', occupiedPort), isFalse);
    } finally {
      await occupied.close();
    }
    expect(await isHostPortAvailable('127.0.0.1', occupiedPort), isTrue);

    final port = await findAvailablePortForHost(
      host: '127.0.0.1',
      startPort: 34000,
      excludePorts: const {34000, 34001},
    );
    expect(port, 34002);
  });
}
