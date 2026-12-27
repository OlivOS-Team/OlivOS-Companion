import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/config_transfer.dart';
import 'package:olivos_companion/data/instance_store.dart';
import 'package:olivos_companion/data/auth_service.dart';
import 'package:olivos_companion/data/instance_version_service.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/state/instances_provider.dart';

import 'support/memory_instance_store.dart';
import 'support/test_fixtures.dart';

Future<void> _deleteDirectory(Directory directory) async {
  for (var attempt = 0; attempt < 10; attempt++) {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
      return;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  if (await directory.exists()) await directory.delete(recursive: true);
}

Future<void> _waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for instances to sync');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class _TestInstanceStore extends InstanceStore {
  _TestInstanceStore({
    required super.dataDirectory,
    required super.profileWatchInterval,
  });

  @override
  Future<void> savePassword(String id, String password) async {}

  @override
  Future<String?> readPassword(String id) async => null;

  @override
  Future<void> deletePassword(String id) async {}
}

ProviderContainer _createContainer(MemoryInstanceStore store) {
  final container = ProviderContainer(
    overrides: [instanceStoreProvider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  return container;
}

class _FakeVersionFetcher extends InstanceVersionFetcher {
  _FakeVersionFetcher(this.handler);

  final Future<OlivOSVersion?> Function(InstanceProfile profile) handler;
  final List<InstanceProfile> requests = [];

  @override
  Future<OlivOSVersion?> fetch(InstanceProfile profile) {
    requests.add(profile);
    return handler(profile);
  }
}

ProviderContainer _createVersionContainer(
  MemoryInstanceStore store,
  InstanceVersionFetcher fetcher,
) {
  final container = ProviderContainer(
    overrides: [
      instanceStoreProvider.overrideWithValue(store),
      instanceVersionFetcherProvider.overrideWithValue(fetcher),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('另一窗口增删改实例后自动同步', () async {
    final directory = await Directory.systemTemp.createTemp(
      'olivos-instance-sync-',
    );
    addTearDown(() => _deleteDirectory(directory));
    const interval = Duration(milliseconds: 20);
    final storeA = _TestInstanceStore(
      dataDirectory: directory,
      profileWatchInterval: interval,
    );
    final storeB = _TestInstanceStore(
      dataDirectory: directory,
      profileWatchInterval: interval,
    );
    final containerA = ProviderContainer(
      overrides: [instanceStoreProvider.overrideWithValue(storeA)],
    );
    final containerB = ProviderContainer(
      overrides: [instanceStoreProvider.overrideWithValue(storeB)],
    );
    addTearDown(containerA.dispose);
    addTearDown(containerB.dispose);
    await storeA.saveProfiles(const []);

    await containerA.read(instancesProvider.future);
    await containerB.read(instancesProvider.future);

    await containerB
        .read(instancesProvider.notifier)
        .addProfile(name: '另一窗口', baseUrl: testBaseUrl, autoLogin: false);
    await _waitFor(() => containerA.read(instancesProvider).value?.length == 1);
    final added = containerA.read(instancesProvider).value!.single;
    expect(added.name, '另一窗口');

    await containerB
        .read(instancesProvider.notifier)
        .updateProfile(
          id: added.id,
          name: '已修改',
          baseUrl: testBaseUrl2,
          autoLogin: false,
        );
    await _waitFor(
      () => containerA.read(instancesProvider).value?.single.name == '已修改',
    );

    await containerB.read(instancesProvider.notifier).removeProfile(added.id);
    await _waitFor(
      () => containerA.read(instancesProvider).value?.isEmpty ?? false,
    );
  });

  test('addProfile 保存实例和自动登录密码', () async {
    final store = MemoryInstanceStore();
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .addProfile(
          name: '主实例',
          baseUrl: testBaseUrl,
          autoLogin: true,
          password: testPassword,
        );

    final profiles = container.read(instancesProvider).value!;
    expect(profiles, hasLength(1));
    expect(profiles.single.name, '主实例');
    expect(store.profiles, hasLength(1));
    expect(store.passwords[profiles.single.id], testPassword);
    expect(store.saveCount, 1);
  });

  test('updateProfile 清理旧版本缓存并处理密码', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'dev',
          name: '旧名称',
          baseUrl: testBaseUrl,
          version: testWebUiVersion,
          versionSlogan: testWebUiSlogan,
        ),
      ],
      initialPasswords: const {'dev': 'old-password'},
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);
    final notifier = container.read(instancesProvider.notifier);

    await notifier.updateProfile(
      id: 'dev',
      name: '新名称',
      baseUrl: testBaseUrl,
      autoLogin: true,
    );
    var profile = container.read(instancesProvider).value!.single;
    expect(profile.name, '新名称');
    expect(profile.version, testWebUiVersion);
    expect(store.passwords['dev'], 'old-password');

    await notifier.updateProfile(
      id: 'dev',
      name: '新名称',
      baseUrl: testBaseUrl2,
      autoLogin: true,
      password: 'new-password',
    );
    profile = container.read(instancesProvider).value!.single;
    expect(profile.version, isNull);
    expect(profile.versionSlogan, isNull);
    expect(store.passwords['dev'], 'new-password');

    await notifier.updateProfile(
      id: 'dev',
      name: '新名称',
      baseUrl: testBaseUrl2,
      autoLogin: false,
    );
    expect(store.passwords.containsKey('dev'), isFalse);
  });

  test('importConfig 更新同地址实例并新增不同地址实例', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'existing', name: '旧名称', baseUrl: testBaseUrl),
      ],
      initialPasswords: const {'existing': 'old-password'},
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    final count = await container.read(instancesProvider.notifier).importConfig(
      [
        const InstanceConfigEntry(
          name: '更新后',
          baseUrl: testBaseUrl,
          autoLogin: false,
        ),
        const InstanceConfigEntry(
          name: '新增',
          baseUrl: testBaseUrl2,
          autoLogin: true,
          password: 'new-password',
        ),
      ],
    );

    final profiles = container.read(instancesProvider).value!;
    expect(count, 2);
    expect(profiles, hasLength(2));
    expect(
      profiles.firstWhere((profile) => profile.id == 'existing').name,
      '更新后',
    );
    expect(store.passwords.containsKey('existing'), isFalse);
    final added = profiles.firstWhere((profile) => profile.name == '新增');
    expect(store.passwords[added.id], 'new-password');
  });

  test('更新不存在的实例会被忽略', () async {
    final store = MemoryInstanceStore();
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .updateProfile(
          id: 'missing',
          name: '不存在',
          baseUrl: testBaseUrl,
          autoLogin: true,
        );

    expect(container.read(instancesProvider).value, isEmpty);
    expect(store.saveCount, 0);
  });

  test('删除空选择或不存在的实例不会写入', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'a', name: 'a', baseUrl: testBaseUrl),
      ],
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    final notifier = container.read(instancesProvider.notifier);
    await notifier.removeProfiles(const []);
    await notifier.removeProfiles(const ['missing']);

    expect(container.read(instancesProvider).value, hasLength(1));
    expect(store.saveCount, 0);
  });

  test('removeProfiles 只删除选中实例及其密码', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'a', name: 'a', baseUrl: testBaseUrl),
        InstanceProfile(id: 'b', name: 'b', baseUrl: testBaseUrl2),
        InstanceProfile(id: 'c', name: 'c', baseUrl: testBaseUrl3),
      ],
      initialPasswords: const {
        'a': 'a-password',
        'b': 'b-password',
        'c': 'c-password',
      },
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await container.read(instancesProvider.notifier).removeProfiles(['a', 'c']);

    final profiles = container.read(instancesProvider).value!;
    expect(profiles.map((profile) => profile.id), ['b']);
    expect(store.passwords, {'b': 'b-password'});
    expect(store.saveCount, 1);
  });

  test('addPreparedProfile 保存本地实例配置与密码', () async {
    final store = MemoryInstanceStore();
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    const localProfile = InstanceProfile(
      id: 'local-1',
      name: '本地实例',
      baseUrl: 'http://127.0.0.1:20480',
      kind: InstanceKind.local,
      local: LocalInstanceConfig(
        tag: '1.0.8-beta.10',
        sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
        instanceDir: r'D:\OlivOS\instances\local-1',
        port: 20480,
      ),
    );
    await container
        .read(instancesProvider.notifier)
        .addPreparedProfile(profile: localProfile, password: 'local-password');

    final profiles = container.read(instancesProvider).value!;
    expect(profiles, hasLength(1));
    expect(profiles.single.isLocal, isTrue);
    expect(profiles.single.local?.tag, '1.0.8-beta.10');
    expect(store.passwords['local-1'], 'local-password');
  });

  test('renameProfile 只修改本地实例名称并保留本地配置', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '旧名称',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
            instanceDir: r'D:\OlivOS\instances\local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .renameProfile('local-1', '  新名称  ');

    final profile = container.read(instancesProvider).value!.single;
    expect(profile.name, '新名称');
    expect(profile.isLocal, isTrue);
    expect(profile.local?.tag, '1.0.8-beta.10');
    expect(store.profiles.single.name, '新名称');
    expect(store.saveCount, 1);

    await container
        .read(instancesProvider.notifier)
        .renameProfile('local-1', '   ');
    expect(container.read(instancesProvider).value!.single.name, '新名称');
  });

  test('updateProfile 保留本地实例类型与本地配置', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '旧名称',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
            instanceDir: r'D:\OlivOS\instances\local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .updateProfile(
          id: 'local-1',
          name: '新名称',
          baseUrl: 'http://127.0.0.1:20480',
          autoLogin: true,
        );

    final profile = container.read(instancesProvider).value!.single;
    expect(profile.name, '新名称');
    expect(profile.isLocal, isTrue);
    expect(profile.local?.tag, '1.0.8-beta.10');
  });

  test('importConfig 不匹配本地实例', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: testBaseUrl,
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: r'D:\OlivOS\sources\1.0.8-beta.10',
            instanceDir: r'D:\OlivOS\instances\local-1',
            port: 20480,
          ),
        ),
      ],
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await container.read(instancesProvider.notifier).importConfig([
      const InstanceConfigEntry(
        name: '导入的远端',
        baseUrl: testBaseUrl,
        autoLogin: true,
      ),
    ]);

    final profiles = container.read(instancesProvider).value!;
    expect(profiles, hasLength(2));
    expect(profiles.where((profile) => profile.isLocal), hasLength(1));
    expect(profiles.where((profile) => !profile.isLocal).single.name, '导入的远端');
  });

  test('reorderProfiles 按 ID 排序、忽略重复与未知 ID 并保留其他实例', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
        InstanceProfile(id: 'three', name: '实例三', baseUrl: testBaseUrl),
      ],
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await container.read(instancesProvider.notifier).reorderProfiles([
      'three',
      'one',
      'missing',
      'three',
    ]);

    expect(store.profiles.map((profile) => profile.id), [
      'three',
      'one',
      'two',
    ]);
    expect(
      container.read(instancesProvider).value!.map((profile) => profile.id),
      ['three', 'one', 'two'],
    );
    expect(store.saveCount, 1);

    await container.read(instancesProvider.notifier).reorderProfiles([
      'three',
      'one',
      'two',
    ]);
    expect(store.saveCount, 1);
  });

  test('reorderProfiles 合并其他窗口新增的实例到末尾', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(id: 'one', name: '实例一', baseUrl: testBaseUrl),
        InstanceProfile(id: 'two', name: '实例二', baseUrl: testBaseUrl2),
      ],
    );
    final container = _createContainer(store);
    await container.read(instancesProvider.future);

    await store.saveProfiles([
      ...store.profiles,
      const InstanceProfile(id: 'extra', name: '新实例', baseUrl: testBaseUrl),
    ]);

    await container.read(instancesProvider.notifier).reorderProfiles([
      'two',
      'one',
    ]);

    expect(store.profiles.map((profile) => profile.id), [
      'two',
      'one',
      'extra',
    ]);
  });

  test('远程实例创建后后台刷新版本且不阻塞创建', () async {
    final store = MemoryInstanceStore();
    final completer = Completer<OlivOSVersion?>();
    final fetcher = _FakeVersionFetcher((profile) => completer.future);
    final container = _createVersionContainer(store, fetcher);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .addProfile(name: '远端', baseUrl: testBaseUrl, autoLogin: false);

    expect(store.profiles.single.version, isNull);
    expect(store.saveCount, 1);
    await _waitFor(() => fetcher.requests.isNotEmpty);
    completer.complete(
      const OlivOSVersion(version: testWebUiVersion, slogan: testWebUiSlogan),
    );
    await _waitFor(() => store.profiles.single.version == testWebUiVersion);
    final profile = container.read(instancesProvider).value!.single;
    expect(profile.version, testWebUiVersion);
    expect(profile.versionSlogan, testWebUiSlogan);
  });

  test('远程实例修改后刷新版本，地址变化先清空旧缓存', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'dev',
          name: '旧名称',
          baseUrl: testBaseUrl,
          version: testWebUiVersion,
          versionSlogan: testWebUiSlogan,
        ),
      ],
    );
    final fetcher = _FakeVersionFetcher((profile) async {
      if (profile.baseUrl == testBaseUrl2) {
        return const OlivOSVersion(version: '1.0.9(309)', slogan: '肃正协议');
      }
      return const OlivOSVersion(
        version: testWebUiVersion,
        slogan: testWebUiSlogan,
      );
    });
    final container = _createVersionContainer(store, fetcher);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .updateProfile(
          id: 'dev',
          name: '新名称',
          baseUrl: testBaseUrl2,
          autoLogin: false,
        );
    await _waitFor(() => store.profiles.single.version == '1.0.9(309)');
    final profile = container.read(instancesProvider).value!.single;
    expect(profile.name, '新名称');
    expect(profile.version, '1.0.9(309)');
    expect(profile.versionSlogan, '肃正协议');
  });

  test('离线远程实例刷新失败时保留缓存版本且不抛出错误', () async {
    final store = MemoryInstanceStore(
      initialProfiles: const [
        InstanceProfile(
          id: 'dev',
          name: '旧名称',
          baseUrl: testBaseUrl,
          version: testWebUiVersion,
          versionSlogan: testWebUiSlogan,
        ),
      ],
    );
    final fetcher = _FakeVersionFetcher((profile) async {
      throw StateError('offline');
    });
    final container = _createVersionContainer(store, fetcher);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .updateProfile(
          id: 'dev',
          name: '离线实例',
          baseUrl: testBaseUrl,
          autoLogin: false,
        );
    await _waitFor(() => fetcher.requests.isNotEmpty);
    final profile = container.read(instancesProvider).value!.single;
    expect(profile.name, '离线实例');
    expect(profile.version, testWebUiVersion);
    expect(profile.versionSlogan, testWebUiSlogan);
  });

  test('启动刷新全部实例并限制并发请求数', () async {
    final profiles = <InstanceProfile>[
      for (var i = 0; i < 10; i++)
        InstanceProfile(
          id: 'remote-$i',
          name: '远端$i',
          baseUrl: 'http://127.0.0.1:${21000 + i}',
        ),
    ];
    final store = MemoryInstanceStore(initialProfiles: profiles);
    var active = 0;
    var maxActive = 0;
    final fetcher = _FakeVersionFetcher((profile) async {
      active++;
      if (active > maxActive) maxActive = active;
      try {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return const OlivOSVersion(
          version: testWebUiVersion,
          slogan: testWebUiSlogan,
        );
      } finally {
        active--;
      }
    });
    final container = _createVersionContainer(store, fetcher);
    await container.read(instancesProvider.future);

    container.read(instancesProvider.notifier).scheduleAllVersionRefresh();
    await _waitFor(
      () => store.profiles.every(
        (profile) => profile.version == testWebUiVersion,
      ),
    );
    expect(fetcher.requests, hasLength(10));
    expect(maxActive, lessThanOrEqualTo(4));
    expect(maxActive, greaterThan(1));
  });

  test('本地实例通过本地方式刷新版本并保持现有显示格式', () async {
    final local = InstanceProfile(
      id: 'local-1',
      name: '本地实例',
      baseUrl: testBaseUrl,
      kind: InstanceKind.local,
      local: const LocalInstanceConfig(
        tag: '1.0.9',
        sourceDir: '/sources/1.0.9',
        instanceDir: '/instances/local-1',
        port: 20480,
      ),
    );
    final store = MemoryInstanceStore();
    final fetcher = _FakeVersionFetcher((profile) async {
      expect(profile.isLocal, isTrue);
      return const OlivOSVersion(version: '1.0.9(309)', slogan: '肃正协议');
    });
    final container = _createVersionContainer(store, fetcher);
    await container.read(instancesProvider.future);

    await container
        .read(instancesProvider.notifier)
        .addPreparedProfile(profile: local);
    await _waitFor(() => store.profiles.single.version == '1.0.9(309)');
    final saved = container.read(instancesProvider).value!.single;
    expect(saved.version, '1.0.9(309)');
    expect(saved.versionSlogan, '肃正协议');
    expect(saved.displayName, '本地实例 · 1.0.9(309) - 肃正协议');
  });
}
