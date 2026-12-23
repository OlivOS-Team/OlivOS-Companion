import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/core/source_channel.dart';
import 'package:olivos_companion/data/source_repository.dart';
import 'package:olivos_companion/models/local_storage_settings.dart';

const _rollingHead = SourceBranchHead(
  branch: 'main',
  commitSha: '0123456789abcdef0123456789abcdef01234567',
  treeSha: 'tree',
);

void main() {
  const tags = <SourceTagInfo>[
    SourceTagInfo(name: '1.0.8-beta.10'),
    SourceTagInfo(name: '1.0.8-beta.9'),
    SourceTagInfo(name: '1.0.8'),
    SourceTagInfo(name: '1.0.7'),
  ];

  test('stable 渠道只选择正式 tag', () {
    expect(preferredTagForChannel(tags, SourceChannel.stable)?.name, '1.0.8');
    expect(
      preferredTagForChannel(const [
        SourceTagInfo(name: '1.0.8-beta.10'),
      ], SourceChannel.stable),
      isNull,
    );
  });

  test('beta 渠道优先预发布 tag，没有时回退最新 tag', () {
    expect(
      preferredTagForChannel(tags, SourceChannel.beta)?.name,
      '1.0.8-beta.10',
    );
    expect(
      preferredTagForChannel(const [
        SourceTagInfo(name: '1.0.8'),
      ], SourceChannel.beta)?.name,
      '1.0.8',
    );
  });

  test('按渠道过滤 tag 列表保持顺序', () {
    expect(
      filterTagsForChannel(tags, SourceChannel.stable).map((t) => t.name),
      ['1.0.8', '1.0.7'],
    );
    expect(filterTagsForChannel(tags, SourceChannel.beta).map((t) => t.name), [
      '1.0.8-beta.10',
      '1.0.8-beta.9',
    ]);
  });

  test('LocalStorageSettings 保存渠道和自动检查设置', () {
    const settings = LocalStorageSettings(
      sourceChannel: SourceChannel.beta,
      autoCheckUpdates: false,
    );
    final restored = LocalStorageSettings.fromJson(
      Map<String, dynamic>.from(settings.toJson()),
    );
    expect(restored.sourceChannel, SourceChannel.beta);
    expect(restored.autoCheckUpdates, isFalse);
    expect(const LocalStorageSettings().sourceChannel, SourceChannel.stable);
    expect(const LocalStorageSettings().autoCheckUpdates, isTrue);
  });

  test('rolling 渠道优先 main 并在不可用时回退 tag', () {
    const catalog = SourceVersionCatalog(tags: tags, rolling: _rollingHead);
    expect(preferredVersionForChannel(catalog, SourceChannel.rolling), 'main');
    expect(preferredVersionOrFallback(catalog, SourceChannel.rolling), 'main');
    expect(
      preferredVersionForChannel(
        const SourceVersionCatalog(tags: tags),
        SourceChannel.rolling,
      ),
      isNull,
    );
    expect(
      preferredVersionOrFallback(
        const SourceVersionCatalog(tags: tags),
        SourceChannel.rolling,
      ),
      '1.0.8',
    );

    final restored = LocalStorageSettings.fromJson(<String, dynamic>{
      'sourceChannel': 'rolling',
    });
    expect(restored.sourceChannel, SourceChannel.rolling);
    expect(
      LocalStorageSettings.fromJson(<String, dynamic>{
        'sourceChannel': 'unknown',
      }).sourceChannel,
      SourceChannel.stable,
    );
    expect(preferredTagForChannel(tags, SourceChannel.rolling), isNull);
    expect(preferredVersionOrFallback(catalog, SourceChannel.stable), '1.0.8');
    expect(
      preferredVersionOrFallback(catalog, SourceChannel.beta),
      '1.0.8-beta.10',
    );
  });
}
