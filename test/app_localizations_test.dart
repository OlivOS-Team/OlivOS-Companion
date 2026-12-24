import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/auth_service.dart';
import 'package:olivos_companion/data/config_transfer.dart';
import 'package:olivos_companion/l10n/app_error_localizations.dart';
import 'package:olivos_companion/l10n/app_localizations.dart';

void main() {
  const zh = AppLocalizations(Locale('zh', 'CN'));
  const en = AppLocalizations(Locale('en'));

  test('关于页中英文案与俄语格言', () {
    expect(zh.aboutTitle, '关于 OlivOS Companion');
    expect(en.aboutTitle, 'About OlivOS Companion');
    expect(zh.remoteAppName, 'OlivOS 远程托盘');
    expect(en.remoteAppName, 'OlivOS Companion Remote');
    expect(zh.aboutMotto, '世界是属于每一个人的。要创造一个充满逻辑并尊重每一个人的世界。');
    expect(en.aboutMotto, startsWith('Мир, принадлежащий всем и каждому'));
    expect(en.aboutMotto, contains('логики и уважения к человеку'));
  });

  test('关于页格言仅中文使用中文，其余语言与英文原文一致', () {
    const russianMotto =
        'Мир, принадлежащий всем и каждому, мир, исполненный логики '
        'и уважения к человеку.';
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = AppLocalizations(locale);
      if (locale.languageCode == 'zh') {
        expect(l10n.aboutMotto, '世界是属于每一个人的。要创造一个充满逻辑并尊重每一个人的世界。');
      } else {
        expect(l10n.aboutMotto, russianMotto, reason: locale.toString());
      }
    }
  });

  test('实例计数使用英文单复数', () {
    expect(zh.selectedCount(1), '已选择 1 个');
    expect(en.selectedCount(1), '1 selected');
    expect(en.selectedCount(2), '2 selected');
    expect(en.instanceCount(1), '1 instance');
    expect(en.instanceCount(2), '2 instances');
    expect(en.deleteSelectedConfirm(1), contains('selected instance'));
    expect(en.deleteSelectedConfirm(2), contains('2 selected instances'));
    expect(en.importedInstances(1), 'Imported 1 instance');
    expect(en.importedInstances(2), 'Imported 2 instances');
  });

  test('系统语言解析支持全部已支持语言并回退英文', () {
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('zh', 'TW')]),
      const Locale('zh', 'CN'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('en', 'US')]),
      const Locale('en'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('fr')]),
      const Locale('fr'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('ja', 'JP')]),
      const Locale('ja'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('ko', 'KR')]),
      const Locale('ko'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('de', 'DE')]),
      const Locale('de'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('es', 'ES')]),
      const Locale('es'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('it', 'IT')]),
      const Locale('it'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('pt', 'BR')]),
      const Locale('pt'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('ru', 'RU')]),
      const Locale('ru'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('eo')]),
      const Locale('eo'),
    );
    expect(
      AppLocalizations.resolveSystemLocale(const [Locale('vi', 'VN')]),
      const Locale('en'),
    );
  });

  test('全部支持语言都提供非空界面文案', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = AppLocalizations(locale);
      expect(l10n.close, isNotEmpty, reason: locale.toString());
      expect(l10n.settings, isNotEmpty, reason: locale.toString());
      expect(l10n.instanceCount(2), contains('2'), reason: locale.toString());
      expect(l10n.localStatusRunning, isNotEmpty, reason: locale.toString());
    }
  });

  test('消息模板支持复数语法与占位符替换', () {
    const template =
        '{count, plural, one {ONE} few {FEW} many {MANY} other {OTHER}}';
    const ru = AppLocalizations(Locale('ru'));
    expect(ru.message('', template, {'count': 1}), 'ONE');
    expect(ru.message('', template, {'count': 2}), 'FEW');
    expect(ru.message('', template, {'count': 5}), 'MANY');
    expect(ru.message('', template, {'count': 11}), 'MANY');
    expect(ru.message('', template, {'count': 21}), 'ONE');
    expect(en.message('', template, {'count': 1}), 'ONE');
    expect(en.message('', template, {'count': 2}), 'OTHER');
    expect(en.message('', 'Hello {name}', {'name': 'World'}), 'Hello World');
    expect(en.message('', 'Missing {name}', const {}), 'Missing {name}');
  });

  test('登录错误按错误码本地化', () {
    expect(
      zh.authFailureMessage(AuthFailure.invalidCredentials),
      '密码不正确或登录凭据已失效',
    );
    expect(
      en.authFailureMessage(AuthFailure.rateLimited),
      'Too many attempts. Please try again later.',
    );
    expect(
      en.authFailureMessage(AuthFailure.httpError, statusCode: 500),
      'Login failed (HTTP 500).',
    );
  });

  test('配置导入错误按错误码本地化', () {
    expect(
      zh.configTransferFailureMessage(ConfigTransferFailure.emptyContent),
      '配置内容为空',
    );
    expect(
      en.configTransferFailureMessage(
        ConfigTransferFailure.malformedInstanceUrl,
        detail: 'not-a-url',
      ),
      'Invalid instance address: not-a-url',
    );
    expect(
      en.configTransferFailureMessage(ConfigTransferFailure.noInstances),
      'The configuration contains no instances.',
    );
  });
}
