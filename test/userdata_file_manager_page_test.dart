import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:olivos_companion/app/theme.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/core/system_file_launcher.dart';
import 'package:olivos_companion/core/userdata_file_picker.dart';
import 'package:olivos_companion/data/local_instance_runtime.dart';
import 'package:olivos_companion/data/local_instance_service.dart';
import 'package:olivos_companion/data/userdata_file_manager.dart';
import 'package:olivos_companion/features/files/userdata_file_manager_page.dart';
import 'package:olivos_companion/features/files/userdata_preview_page.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';
import 'package:olivos_companion/models/instance_profile.dart';
import 'package:olivos_companion/state/instances_provider.dart';
import 'package:olivos_companion/state/local_instances_provider.dart';
import 'package:olivos_companion/state/userdata_picker_providers.dart';
import 'package:path/path.dart' as p;

import 'support/memory_instance_store.dart';

class _FakeLauncher extends SystemFileLauncher {
  _FakeLauncher();

  final opened = <({String path, String mimeType})>[];
  final openedDirectories = <String>[];
  SystemFileException? directoryError;

  @override
  Future<void> openFile({
    required String path,
    required String mimeType,
  }) async {
    opened.add((path: path, mimeType: mimeType));
  }

  @override
  Future<void> openDirectory({required String path}) async {
    final error = directoryError;
    if (error != null) throw error;
    openedDirectories.add(path);
  }
}

class _RunningService extends LocalInstanceService {
  static const runningState = LocalInstanceState(
    status: LocalInstanceStateStatus.running,
    pid: 4321,
  );

  final _controller =
      StreamController<Map<String, LocalInstanceState>>.broadcast();

  @override
  Stream<Map<String, LocalInstanceState>> get stateStream {
    scheduleMicrotask(() {
      if (!_controller.isClosed) {
        _controller.add(const {'local-1': runningState});
      }
    });
    return _controller.stream;
  }

  @override
  LocalInstanceState stateOf(String instanceId) =>
      instanceId == 'local-1' ? runningState : LocalInstanceState.stopped;

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

class _FakeNode {
  _FakeNode.folder()
    : isDirectory = true,
      text = null,
      bytes = null,
      isLink = false;

  _FakeNode.text(this.text) : isDirectory = false, bytes = null, isLink = false;

  _FakeNode.bytes(this.bytes)
    : isDirectory = false,
      text = null,
      isLink = false;

  _FakeNode.link()
    : isDirectory = false,
      text = null,
      bytes = null,
      isLink = true;

  bool isDirectory;
  String? text;
  List<int>? bytes;
  bool isLink;

  int get size =>
      isDirectory ? 0 : (bytes?.length ?? utf8.encode(text ?? '').length);
}

class _FakeUserdataFileManager extends UserdataFileManager {
  _FakeUserdataFileManager({required String rootPath, super.localDirectories})
    : super(
        roots: [UserdataRoot(id: 'userdata', path: rootPath, isPrimary: true)],
      );

  final Map<String, _FakeNode> nodes = {};
  final downloads = <({String sourcePath, String destinationPath})>[];
  static final DateTime fixedTime = DateTime(2026, 12, 21, 12, 0);

  String _key(String path) => p.normalize(p.absolute(path));

  void _ensureParents(String path) {
    final parent = p.dirname(path);
    if (p.equals(parent, path) || parent.length < primaryRootPath.length) {
      return;
    }
    final parentKey = _key(parent);
    if (!nodes.containsKey(parentKey)) {
      nodes[parentKey] = _FakeNode.folder();
      _ensureParents(parentKey);
    }
  }

  void addFolder(String path) {
    final key = _key(path);
    if (p.equals(key, _key(primaryRootPath))) {
      nodes.putIfAbsent(key, _FakeNode.folder);
      return;
    }
    _ensureParents(key);
    nodes[key] = _FakeNode.folder();
  }

  void addText(String path, String text) {
    final key = _key(path);
    _ensureParents(key);
    nodes[key] = _FakeNode.text(text);
  }

  void addBytes(String path, List<int> bytes) {
    final key = _key(path);
    _ensureParents(key);
    nodes[key] = _FakeNode.bytes(bytes);
  }

  void addLink(String path) {
    final key = _key(path);
    _ensureParents(key);
    nodes[key] = _FakeNode.link();
  }

  bool _isProtectedKey(String key) {
    final relative = p.relative(key, from: _key(primaryRootPath));
    final top = relative.split(p.separator).first.toLowerCase();
    return top == 'instances.json' ||
        top == 'settings.json' ||
        top == 'webview2' ||
        top == 'flutter_secure_storage.dat';
  }

  void _assertMutable(String path, UserdataProtection protection) {
    final key = _key(path);
    if (_isProtectedKey(key)) {
      throw const UserdataFileException(
        '该路径为应用受保护文件，不能修改或删除',
        code: UserdataFileErrorCode.protected,
      );
    }
    for (final root in protection.blockedWriteRoots) {
      final rootKey = _key(root);
      if (p.equals(key, rootKey) || p.isWithin(rootKey, key)) {
        throw const UserdataFileException(
          '实例正在运行，请先停止实例后再操作该路径',
          code: UserdataFileErrorCode.busy,
        );
      }
    }
  }

  @override
  bool isProtectedPath(String path) => _isProtectedKey(_key(path));

  @override
  bool mayInvalidateInstances(String path) {
    final key = _key(path);
    return key.contains('${p.separator}instances${p.separator}') ||
        key.contains('${p.separator}sources${p.separator}');
  }

  @override
  Future<List<UserdataEntry>> listDirectory(String path) async {
    final directory = _key(path);
    final node = nodes[directory];
    if (node == null) {
      throw const UserdataFileException(
        '文件或文件夹不存在',
        code: UserdataFileErrorCode.notFound,
      );
    }
    if (!node.isDirectory) {
      throw const UserdataFileException(
        '目标不是目录',
        code: UserdataFileErrorCode.notDirectory,
      );
    }
    final entries = <UserdataEntry>[];
    for (final entry in nodes.entries) {
      if (!p.equals(p.dirname(entry.key), directory)) continue;
      if (p.equals(entry.key, directory)) continue;
      entries.add(
        UserdataEntry(
          name: p.basename(entry.key),
          path: entry.key,
          isDirectory: entry.value.isDirectory,
          isSymbolicLink: entry.value.isLink,
          size: entry.value.size,
          modifiedAt: fixedTime,
        ),
      );
    }
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  @override
  Future<String> createDirectory({
    required String parentPath,
    required String name,
    UserdataProtection protection = const UserdataProtection(),
  }) async {
    final parent = _key(parentPath);
    if (nodes[parent]?.isDirectory != true) {
      throw const UserdataFileException(
        '父目录不存在或不是目录',
        code: UserdataFileErrorCode.notDirectory,
      );
    }
    final target = p.join(parent, name);
    if (nodes.containsKey(_key(target))) {
      throw const UserdataFileException(
        '同名文件或文件夹已存在',
        code: UserdataFileErrorCode.conflict,
      );
    }
    _assertMutable(target, protection);
    nodes[_key(target)] = _FakeNode.folder();
    return target;
  }

  @override
  Future<String> rename({
    required String path,
    required String newName,
    UserdataProtection protection = const UserdataProtection(),
  }) async {
    final source = _key(path);
    if (!nodes.containsKey(source)) {
      throw const UserdataFileException(
        '文件或文件夹不存在',
        code: UserdataFileErrorCode.notFound,
      );
    }
    _assertMutable(source, protection);
    final target = p.join(p.dirname(source), newName);
    if (nodes.containsKey(_key(target))) {
      throw const UserdataFileException(
        '同名文件或文件夹已存在',
        code: UserdataFileErrorCode.conflict,
      );
    }
    _assertMutable(target, protection);
    final moved = <String, _FakeNode>{};
    for (final entry in nodes.entries.toList()) {
      if (p.equals(entry.key, source) || p.isWithin(source, entry.key)) {
        final suffix = entry.key.substring(source.length);
        moved[target + suffix] = entry.value;
        nodes.remove(entry.key);
      }
    }
    nodes.addAll(moved);
    return target;
  }

  @override
  Future<void> delete({
    required String path,
    UserdataProtection protection = const UserdataProtection(),
  }) async {
    final target = _key(path);
    if (!nodes.containsKey(target)) {
      throw const UserdataFileException(
        '文件或文件夹不存在',
        code: UserdataFileErrorCode.notFound,
      );
    }
    _assertMutable(target, protection);
    nodes.removeWhere(
      (key, _) => p.equals(key, target) || p.isWithin(target, key),
    );
  }

  @override
  Future<UserdataPreviewInfo> previewInfo(String path) async {
    final key = _key(path);
    final node = nodes[key];
    if (node == null) {
      throw const UserdataFileException(
        '文件不存在',
        code: UserdataFileErrorCode.notFound,
      );
    }
    if (node.isDirectory) {
      throw const UserdataFileException(
        '目标不是文件',
        code: UserdataFileErrorCode.isDirectory,
      );
    }
    final name = p.basename(key);
    return UserdataPreviewInfo(
      path: key,
      name: name,
      size: node.size,
      modifiedAt: fixedTime,
      kind: userdataFileKindForName(name),
      mimeType: mimeTypeForFileName(name) ?? 'application/octet-stream',
    );
  }

  @override
  Future<UserdataTextPreview> readTextPreview(
    String path, {
    int maxBytes = 2 * 1024 * 1024,
  }) async {
    final node = nodes[_key(path)];
    if (node == null || node.isDirectory) {
      throw const UserdataFileException(
        '只能预览文件',
        code: UserdataFileErrorCode.isDirectory,
      );
    }
    final text = node.text;
    if (text == null) {
      throw const UserdataFileException(
        '该文件看起来是二进制文件，无法以文本方式预览',
        code: UserdataFileErrorCode.unsupported,
      );
    }
    return UserdataTextPreview(
      content: text,
      totalBytes: utf8.encode(text).length,
      truncated: false,
    );
  }

  @override
  Future<UserdataUploadResult> uploadFile({
    required String targetDirectory,
    required String fileName,
    required Stream<List<int>> source,
    int? totalBytes,
    UserdataConflictPolicy conflictPolicy = UserdataConflictPolicy.autoRename,
    UserdataProtection protection = const UserdataProtection(),
    UserdataTransferProgress? onProgress,
  }) async {
    final bytes = <int>[];
    await for (final chunk in source) {
      bytes.addAll(chunk);
      onProgress?.call(bytes.length, totalBytes);
    }
    final directory = _key(targetDirectory);
    var target = p.join(directory, fileName);
    if (nodes.containsKey(_key(target))) {
      switch (conflictPolicy) {
        case UserdataConflictPolicy.skip:
          return const UserdataUploadResult(skipped: true);
        case UserdataConflictPolicy.overwrite:
          _assertMutable(target, protection);
        case UserdataConflictPolicy.autoRename:
          final dot = fileName.lastIndexOf('.');
          final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
          final ext = dot > 0 ? fileName.substring(dot) : '';
          var index = 1;
          while (nodes.containsKey(
            _key(p.join(directory, '$stem ($index)$ext')),
          )) {
            index++;
          }
          target = p.join(directory, '$stem ($index)$ext');
          _assertMutable(target, protection);
      }
    } else {
      _assertMutable(target, protection);
    }
    nodes[_key(target)] = _FakeNode.bytes(bytes);
    return UserdataUploadResult(
      entry: UserdataEntry(
        name: p.basename(target),
        path: target,
        isDirectory: false,
        isSymbolicLink: false,
        size: bytes.length,
        modifiedAt: fixedTime,
      ),
    );
  }

  @override
  Future<String> copyFileTo({
    required String sourcePath,
    required String destinationPath,
    UserdataTransferProgress? onProgress,
  }) async {
    final size = nodes[_key(sourcePath)]?.size ?? 0;
    onProgress?.call(size, size);
    downloads.add((
      sourcePath: _key(sourcePath),
      destinationPath: destinationPath,
    ));
    return p.normalize(p.absolute(destinationPath));
  }
}

Widget _wrapPage({
  required UserdataFileManager manager,
  String? initialPath,
  MemoryInstanceStore? store,
  LocalInstanceService? service,
  SystemFileLauncher? launcher,
  bool? systemFileManagerSupportedOverride,
  UserdataUploadFilesPicker? uploadPicker,
  UserdataSaveTargetPicker? savePicker,
}) {
  return ProviderScope(
    overrides: [
      instanceStoreProvider.overrideWithValue(store ?? MemoryInstanceStore()),
      if (launcher != null)
        systemFileLauncherProvider.overrideWithValue(launcher),
      if (service != null)
        localInstanceServiceProvider.overrideWithValue(service),
      if (uploadPicker != null)
        userdataUploadFilesPickerProvider.overrideWithValue(uploadPicker),
      if (savePicker != null)
        userdataSaveTargetPickerProvider.overrideWithValue(savePicker),
    ],
    child: MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      theme: buildOlivOSTheme(Brightness.light),
      home: UserdataFileManagerPage(
        manager: manager,
        initialPath: initialPath,
        systemFileManagerSupportedOverride: systemFileManagerSupportedOverride,
      ),
    ),
  );
}

void main() {
  late Directory temp;
  late String rootPath;
  late _FakeUserdataFileManager manager;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('olivos-fm-page-');
    rootPath = p.join(temp.path, 'userdata');
    manager = _FakeUserdataFileManager(rootPath: rootPath);
    manager.addFolder(rootPath);
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {
      // Best-effort cleanup.
    }
  });

  testWidgets('浏览目录、进入文件夹、上级导航与面包屑', (tester) async {
    manager.addText(p.join(rootPath, 'docs', 'a.txt'), 'a');
    manager.addText(p.join(rootPath, 'note.txt'), 'note');
    await tester.pumpWidget(_wrapPage(manager: manager));
    await tester.pumpAndSettle();

    expect(find.text('文件管理器'), findsOneWidget);
    expect(find.text('docs'), findsOneWidget);
    expect(find.text('note.txt'), findsOneWidget);
    expect(find.byKey(const Key('file-breadcrumb-root')), findsOneWidget);

    await tester.tap(find.byKey(const Key('file-entry-docs')));
    await tester.pumpAndSettle();
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('note.txt'), findsNothing);
    expect(find.text('docs'), findsOneWidget);

    await tester.tap(find.byKey(const Key('file-manager-up')));
    await tester.pumpAndSettle();
    expect(find.text('note.txt'), findsOneWidget);
    expect(find.text('a.txt'), findsNothing);

    await tester.tap(find.byKey(const Key('file-breadcrumb-root')));
    await tester.pumpAndSettle();
    expect(find.text('docs'), findsOneWidget);
  });

  testWidgets('新建文件夹、重命名与删除', (tester) async {
    manager.addText(p.join(rootPath, 'note.txt'), 'note');
    await tester.pumpWidget(_wrapPage(manager: manager));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('file-manager-new-folder')));
    await tester.pumpAndSettle();
    expect(find.text('新建文件夹'), findsWidgets);
    await tester.enterText(find.byKey(const Key('new-folder-name')), 'newdir');
    await tester.pump();
    await tester.tap(find.byKey(const Key('new-folder-confirm')));
    await tester.pumpAndSettle();
    expect(manager.nodes.containsKey(p.join(rootPath, 'newdir')), isTrue);
    expect(find.text('newdir'), findsOneWidget);
    expect(find.text('已创建文件夹 newdir'), findsOneWidget);

    await tester.tap(find.byKey(const Key('file-entry-menu-newdir')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('file-rename-field')),
      'renamed',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('file-rename-confirm')));
    await tester.pumpAndSettle();
    expect(manager.nodes.containsKey(p.join(rootPath, 'newdir')), isFalse);
    expect(manager.nodes.containsKey(p.join(rootPath, 'renamed')), isTrue);
    expect(find.text('renamed'), findsOneWidget);

    await tester.tap(find.byKey(const Key('file-entry-menu-renamed')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    expect(find.text('删除确认'), findsOneWidget);
    expect(find.textContaining('renamed'), findsWidgets);
    await tester.tap(find.byKey(const Key('file-delete-confirm')));
    await tester.pumpAndSettle();
    expect(manager.nodes.containsKey(p.join(rootPath, 'renamed')), isFalse);
    expect(find.text('renamed'), findsNothing);
  });

  testWidgets('文本与图片应用内预览、复制文本与刷新', (tester) async {
    final clipboardCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') clipboardCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    manager.addText(p.join(rootPath, 'note.txt'), '你好，世界');
    final pngPath = p.join(rootPath, 'pic.png');
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    File(pngPath).parent.createSync(recursive: true);
    File(pngPath).writeAsBytesSync(pngBytes);
    manager.addBytes(pngPath, pngBytes);

    await tester.pumpWidget(_wrapPage(manager: manager));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('file-entry-note.txt')));
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text('你好，世界'), findsOneWidget);
    expect(find.byKey(const Key('preview-copy-text')), findsOneWidget);
    await tester.tap(find.byKey(const Key('preview-copy-text')));
    await tester.pumpAndSettle();
    expect(clipboardCalls, hasLength(1));
    expect((clipboardCalls.single.arguments as Map)['text'], '你好，世界');
    expect(find.text('已复制到剪贴板'), findsOneWidget);
    expect(find.byKey(const Key('preview-refresh')), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('file-entry-pic.png')));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    await tester.tap(find.byKey(const Key('preview-refresh')));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('受保护文件菜单不提供删除与重命名；音视频调用系统播放器', (tester) async {
    manager.addText(p.join(rootPath, 'instances.json'), '[]');
    final audioPath = p.join(rootPath, 'audio.mp3');
    manager.addBytes(audioPath, utf8.encode('fake-audio'));
    final launcher = _FakeLauncher();
    await tester.pumpWidget(_wrapPage(manager: manager, launcher: launcher));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('file-entry-menu-instances.json')));
    await tester.pumpAndSettle();
    expect(find.text('下载').last, findsOneWidget);
    expect(find.text('重命名'), findsNothing);
    expect(find.text('删除'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('file-entry-audio.mp3')));
    await tester.pumpAndSettle();
    expect(launcher.opened, hasLength(1));
    expect(launcher.opened.single.path, audioPath);
    expect(launcher.opened.single.mimeType, 'audio/mpeg');

    await tester.tap(find.byKey(const Key('file-entry-menu-audio.mp3')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(find.text('使用系统播放器打开'), findsOneWidget);
    await tester.tap(find.byKey(const Key('preview-open-external')));
    await tester.pumpAndSettle();
    expect(launcher.opened, hasLength(2));
  });

  testWidgets('运行中实例路径在界面中阻止删除', (tester) async {
    final instanceDir = p.join(rootPath, 'olivos', 'instances', 'local-1');
    final confDir = p.join(instanceDir, 'data', 'conf');
    final configPath = p.join(confDir, 'config.json');
    manager.addText(configPath, '{}');
    final localDirectories = LocalDirectories(
      root: Directory(p.join(rootPath, 'olivos')),
      sources: Directory(p.join(rootPath, 'olivos', 'sources')),
      instances: Directory(p.join(rootPath, 'olivos', 'instances')),
      runtimes: Directory(p.join(rootPath, 'olivos', 'runtimes')),
      cache: Directory(p.join(rootPath, 'olivos', 'cache')),
    );
    final protectedManager = _FakeUserdataFileManager(
      rootPath: rootPath,
      localDirectories: localDirectories,
    );
    protectedManager.addText(configPath, '{}');
    final store = MemoryInstanceStore(
      initialProfiles: [
        InstanceProfile(
          id: 'local-1',
          name: '本地实例',
          baseUrl: 'http://127.0.0.1:20480',
          kind: InstanceKind.local,
          local: LocalInstanceConfig(
            tag: '1.0.8-beta.10',
            sourceDir: '',
            instanceDir: instanceDir,
            port: 20480,
            runtimeMode: LocalRuntimeMode.release,
            executablePath: p.join(instanceDir, 'runtime', 'OlivOS.exe'),
          ),
        ),
      ],
    );
    final service = _RunningService();
    addTearDown(service.dispose);
    await tester.pumpWidget(
      _wrapPage(
        manager: protectedManager,
        initialPath: confDir,
        store: store,
        service: service,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('file-entry-menu-config.json')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('file-delete-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('实例正在运行，请先停止实例后再操作该路径'), findsOneWidget);
    expect(protectedManager.nodes.containsKey(configPath), isTrue);
  });

  testWidgets('上传冲突处理与下载保存流程', (tester) async {
    manager.addText(p.join(rootPath, 'a.txt'), 'old');
    var uploads = <XFile>[
      XFile.fromData(
        utf8.encode('new-a'),
        path: p.join(temp.path, 'picked', 'a.txt'),
      ),
      XFile.fromData(
        utf8.encode('new-b'),
        path: p.join(temp.path, 'picked', 'b.txt'),
      ),
    ];
    final saved = <String>[];
    await tester.pumpWidget(
      _wrapPage(
        manager: manager,
        uploadPicker: () async => uploads,
        savePicker:
            ({
              required String suggestedName,
              required String mimeType,
              required List<String> extensions,
              required String typeLabel,
            }) async {
              saved.add(suggestedName);
              return UserdataSaveTarget(
                path: p.join(temp.path, 'out', suggestedName),
                shareAfter: false,
              );
            },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('file-manager-upload')));
    await tester.pumpAndSettle();
    expect(find.text('存在同名文件'), findsOneWidget);
    await tester.tap(find.byKey(const Key('upload-conflict-rename')));
    await tester.pumpAndSettle();
    expect(
      utf8.decode(manager.nodes[p.join(rootPath, 'a (1).txt')]!.bytes!),
      'new-a',
    );
    expect(
      utf8.decode(manager.nodes[p.join(rootPath, 'b.txt')]!.bytes!),
      'new-b',
    );
    expect(find.text('已上传 2 个文件'), findsOneWidget);

    uploads = [
      XFile.fromData(
        utf8.encode('ignored'),
        path: p.join(temp.path, 'picked', 'a.txt'),
      ),
    ];
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await tester.tap(find.byKey(const Key('file-manager-upload')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('upload-conflict-skip')));
    await tester.pumpAndSettle();
    expect(find.text('已上传 0 个文件，跳过 1 个冲突文件'), findsOneWidget);
    expect(manager.nodes[p.join(rootPath, 'a.txt')]!.text, 'old');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('file-entry-menu-a.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(saved, ['a.txt']);
    expect(manager.downloads.single.sourcePath, p.join(rootPath, 'a.txt'));
    expect(
      manager.downloads.single.destinationPath,
      p.join(temp.path, 'out', 'a.txt'),
    );
    expect(find.textContaining('已保存到：'), findsOneWidget);
  });

  testWidgets('桌面顶部栏刷新按钮右侧提供在系统文件管理器中打开按钮', (tester) async {
    manager.addText(p.join(rootPath, 'note.txt'), 'note');
    final launcher = _FakeLauncher();
    await tester.pumpWidget(_wrapPage(manager: manager, launcher: launcher));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('file-manager-open-system')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('file-manager-refresh'))).dx,
      lessThan(
        tester.getTopLeft(find.byKey(const Key('file-manager-open-system'))).dx,
      ),
    );
    await tester.tap(find.byKey(const Key('file-manager-open-system')));
    await tester.pumpAndSettle();
    expect(launcher.openedDirectories, [rootPath]);

    launcher.directoryError = const SystemFileException('boom');
    await tester.tap(find.byKey(const Key('file-manager-open-system')));
    await tester.pump();
    expect(find.text('无法在系统文件管理器中打开：boom'), findsOneWidget);
  });

  testWidgets('不支持系统文件管理器的平台隐藏打开按钮', (tester) async {
    await tester.pumpWidget(
      _wrapPage(manager: manager, systemFileManagerSupportedOverride: false),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('file-manager-open-system')), findsNothing);
    expect(find.byKey(const Key('file-manager-refresh')), findsOneWidget);
  });
}
