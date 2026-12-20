import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:olivos_companion/core/local_paths.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/models/network_settings.dart';
import 'package:path/path.dart' as p;

const _tag = '1.0.8-beta.10';
const _commitSha = 'commit-sha';
const _treeSha = 'tree-sha';

String _blobSha(List<int> bytes) {
  final header = utf8.encode('blob ${bytes.length}\u0000');
  return sha1.convert(<int>[...header, ...bytes]).toString();
}

List<int> _buildZip(Map<String, String> files, {String? root}) {
  final archive = Archive();
  final directory = root ?? 'OlivOS-$_tag';
  files.forEach((path, content) {
    archive.add(ArchiveFile.bytes('$directory/$path', utf8.encode(content)));
  });
  return ZipEncoder().encodeBytes(archive);
}

Map<String, dynamic> _treeJson(Map<String, String> files) {
  return <String, dynamic>{
    'sha': _treeSha,
    'truncated': false,
    'tree': [
      for (final entry in files.entries)
        <String, dynamic>{
          'path': entry.key,
          'type': 'blob',
          'sha': _blobSha(utf8.encode(entry.value)),
        },
    ],
  };
}

LocalDirectories _directories(Directory root) {
  return LocalDirectories(
    root: root,
    sources: Directory(p.join(root.path, 'sources')),
    instances: Directory(p.join(root.path, 'instances')),
    runtimes: Directory(p.join(root.path, 'runtimes')),
    cache: Directory(p.join(root.path, 'cache')),
  );
}

MockClient _fakeGitHub({
  required Map<String, String> files,
  required List<Uri> requests,
  int directStatus = 200,
  int proxyStatus = 200,
  List<int>? zipBytes,
}) {
  final tree = _treeJson(files);
  final archiveBytes = zipBytes ?? _buildZip(files);
  return MockClient((request) async {
    requests.add(request.url);
    final url = request.url;
    if (url.host == 'api.github.com') {
      if (url.path == '/repos/OlivOS-Team/OlivOS/tags') {
        return http.Response(
          jsonEncode([
            <String, dynamic>{
              'name': _tag,
              'commit': <String, dynamic>{'sha': _commitSha},
            },
            <String, dynamic>{
              'name': '1.0.8',
              'commit': <String, dynamic>{'sha': 'stable-sha'},
            },
          ]),
          200,
        );
      }
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/ref/tags/$_tag') {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'ref': 'refs/tags/$_tag',
            'object': <String, dynamic>{'type': 'commit', 'sha': _commitSha},
          }),
          200,
        );
      }
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/commits/$_commitSha') {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'sha': _commitSha,
            'tree': <String, dynamic>{'sha': _treeSha},
          }),
          200,
        );
      }
      if (url.path == '/repos/OlivOS-Team/OlivOS/git/trees/$_treeSha') {
        return http.Response(jsonEncode(tree), 200);
      }
      return http.Response('not found', 404);
    }
    if (url.toString().contains('/archive/refs/tags/$_tag.zip')) {
      if (url.host == 'gh-proxy.com') {
        return http.Response.bytes(
          proxyStatus == 200 ? archiveBytes : <int>[],
          proxyStatus,
        );
      }
      return http.Response.bytes(
        directStatus == 200 ? archiveBytes : <int>[],
        directStatus,
      );
    }
    return http.Response('not found', 404);
  });
}

void main() {
  test('listTags 解析标签并标记预发布', () async {
    final requests = <Uri>[];
    final client = _fakeGitHub(files: const {'a.txt': 'a'}, requests: requests);
    final repository = SourceRepository(client: client);

    final tags = await repository.listTags();

    expect(tags.map((t) => t.name).toList(), [_tag, '1.0.8']);
    expect(tags.first.isPrerelease, isTrue);
    expect(tags.last.isPrerelease, isFalse);
    expect(tags.first.commitSha, _commitSha);
  });

  test('ensureSnapshot 下载、校验并缓存源码，重复调用不再请求', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-source-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = _directories(temp);
    final requests = <Uri>[];
    const files = <String, String>{
      'OlivOS/core.py': "print('hello')\n",
      'conf/default.json': '{"a": 1}\n',
    };
    final client = _fakeGitHub(files: files, requests: requests);
    final repository = SourceRepository(client: client);

    final snapshot = await repository.ensureSnapshot(
      tag: _tag,
      directories: directories,
    );

    expect(snapshot.tag, _tag);
    expect(snapshot.commitSha, _commitSha);
    expect(snapshot.treeSha, _treeSha);
    expect(snapshot.routeId, 'direct');
    expect(snapshot.fileCount, 2);
    expect(snapshot.directory, p.join(directories.sources.path, _tag));
    expect(
      await File(p.join(snapshot.directory, 'OlivOS', 'core.py'))
          .readAsString(),
      "print('hello')\n",
    );
    expect(
      await File(p.join(snapshot.directory, 'conf', 'default.json'))
          .readAsString(),
      '{"a": 1}\n',
    );
    expect(
      File(p.join(directories.sources.path, '.metadata', '$_tag.json'))
          .existsSync(),
      isTrue,
    );
    expect(
      requests.any(
        (uri) =>
            uri.host == 'github.com' &&
            uri.path.endsWith('/archive/refs/tags/$_tag.zip'),
      ),
      isTrue,
    );

    final requestCount = requests.length;
    final cached = await repository.ensureSnapshot(
      tag: _tag,
      directories: directories,
    );
    expect(cached.commitSha, _commitSha);
    expect(requests.length, requestCount);
  });

  test('归档内容与 GitHub 树哈希不一致时校验失败且不落地', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-source-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = _directories(temp);
    final requests = <Uri>[];
    const files = <String, String>{'OlivOS/core.py': "print('hello')\n"};
    final tampered = _buildZip(const {'OlivOS/core.py': "print('tampered')\n"});
    final client = _fakeGitHub(
      files: files,
      requests: requests,
      zipBytes: tampered,
    );
    final repository = SourceRepository(client: client);

    await expectLater(
      repository.ensureSnapshot(tag: _tag, directories: directories),
      throwsA(isA<SourceException>()),
    );
    expect(
      Directory(p.join(directories.sources.path, _tag)).existsSync(),
      isFalse,
    );
    expect(
      Directory(directories.sources.path)
          .listSync()
          .where((entry) => p.basename(entry.path).startsWith('.tmp-')),
      isEmpty,
    );
  });

  test('直连失败时自动回退到代理站', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-source-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = _directories(temp);
    final requests = <Uri>[];
    const files = <String, String>{'OlivOS/core.py': 'ok'};
    final client = _fakeGitHub(
      files: files,
      requests: requests,
      directStatus: 500,
      proxyStatus: 200,
    );
    final repository = SourceRepository(client: client);

    final snapshot = await repository.ensureSnapshot(
      tag: _tag,
      directories: directories,
      network: const NetworkSettings(),
    );

    expect(snapshot.routeId, 'gh-proxy-com');
    expect(
      requests.any(
        (uri) =>
            uri.host == 'gh-proxy.com' &&
            uri.toString().contains(
              'github.com/OlivOS-Team/OlivOS/archive/refs/tags/$_tag.zip',
            ),
      ),
      isTrue,
    );
  });

  test('归档缺少文件时校验失败', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-source-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = _directories(temp);
    final requests = <Uri>[];
    const files = <String, String>{
      'OlivOS/core.py': 'ok',
      'conf/default.json': '{}',
    };
    final client = _fakeGitHub(
      files: files,
      requests: requests,
      zipBytes: _buildZip(const {'OlivOS/core.py': 'ok'}),
    );
    final repository = SourceRepository(client: client);

    await expectLater(
      repository.ensureSnapshot(tag: _tag, directories: directories),
      throwsA(isA<SourceException>()),
    );
  });

  test('GitHub API 直连失败时自动经代理站请求并下载', () async {
    final temp = await Directory.systemTemp.createTemp('olivos-source-');
    addTearDown(() => temp.delete(recursive: true));
    final directories = _directories(temp);
    final calls = <Uri>[];
    const files = <String, String>{'OlivOS/core.py': 'ok'};
    final zipBytes = _buildZip(files);
    final tree = _treeJson(files);
    final client = MockClient((request) async {
      final url = request.url;
      calls.add(url);
      if (url.host == 'api.github.com') {
        return http.Response('blocked', 500);
      }
      if (url.host == 'gh-proxy.com' &&
          url.toString().contains('api.github.com')) {
        if (url.path.endsWith('/tags')) {
          return http.Response(
            jsonEncode([
              {
                'name': _tag,
                'commit': {'sha': _commitSha},
              },
            ]),
            200,
          );
        }
        if (url.path.contains('/git/ref/tags/')) {
          return http.Response(
            jsonEncode({
              'object': {'type': 'commit', 'sha': _commitSha},
            }),
            200,
          );
        }
        if (url.path.contains('/git/commits/')) {
          return http.Response(
            jsonEncode({
              'tree': {'sha': _treeSha},
            }),
            200,
          );
        }
        if (url.path.contains('/git/trees/')) {
          return http.Response(jsonEncode(tree), 200);
        }
      }
      if (url.host == 'gh-proxy.com' &&
          url.toString().contains('/archive/refs/tags/$_tag.zip')) {
        return http.Response.bytes(zipBytes, 200);
      }
      return http.Response('not found', 404);
    });
    final repository = SourceRepository(client: client);

    final tags = await repository.listTags();
    expect(tags.map((tag) => tag.name), [_tag]);

    final snapshot = await repository.ensureSnapshot(
      tag: _tag,
      directories: directories,
    );
    expect(snapshot.routeId, 'gh-proxy-com');
    expect(
      calls.any(
        (url) => url.host == 'api.github.com' && url.path.contains('/tags'),
      ),
      isTrue,
    );
    expect(
      calls.any(
        (url) =>
            url.host == 'gh-proxy.com' &&
            url.toString().contains('api.github.com'),
      ),
      isTrue,
    );
  });
}
