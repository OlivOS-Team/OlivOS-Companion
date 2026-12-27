import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../core/platform_capabilities.dart';
import 'translations/translations.dart';

class AppLocalizations {
  const AppLocalizations(this.locale);

  static const supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh', 'CN'),
    Locale('ja'),
    Locale('ko'),
    Locale('de'),
    Locale('fr'),
    Locale('es'),
    Locale('it'),
    Locale('pt'),
    Locale('ru'),
    Locale('eo'),
  ];

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  final Locale locale;

  static AppLocalizations of(BuildContext context) {
    final localizations = Localizations.of<AppLocalizations>(
      context,
      AppLocalizations,
    );
    assert(localizations != null, 'AppLocalizations.delegate is missing.');
    return localizations!;
  }

  static Locale resolveSystemLocale(List<Locale>? systemLocales) {
    for (final locale in systemLocales ?? const <Locale>[]) {
      switch (locale.languageCode) {
        case 'zh':
          return const Locale('zh', 'CN');
        case 'en':
          return const Locale('en');
        case 'ja':
          return const Locale('ja');
        case 'ko':
          return const Locale('ko');
        case 'de':
          return const Locale('de');
        case 'fr':
          return const Locale('fr');
        case 'es':
          return const Locale('es');
        case 'it':
          return const Locale('it');
        case 'pt':
          return const Locale('pt');
        case 'ru':
          return const Locale('ru');
        case 'eo':
          return const Locale('eo');
      }
    }
    return const Locale('en');
  }

  bool get _isChinese => locale.languageCode == 'zh';

  /// Localizes a message.
  ///
  /// [zh] and [en] are the inline Chinese and English templates. Other
  /// languages look up the translation table by [key] (defaults to the English
  /// template). Templates may contain `{name}` placeholders and
  /// `{name, plural, one {...} other {...}}` blocks.
  String _t(String zh, String en, [Map<String, Object?>? params, String? key]) {
    final code = locale.languageCode;
    final template = switch (code) {
      'zh' => zh,
      'en' => en,
      _ => appTranslations[code]?[key ?? en] ?? en,
    };
    if (params == null) return template;
    return _interpolate(template, params, code);
  }

  /// Public entry point for the error message localization extension.
  String message(String zh, String en, [Map<String, Object?>? params]) =>
      _t(zh, en, params);

  String _instances(int count) {
    final c = '$count';
    return switch (locale.languageCode) {
      'zh' => '$c 个实例',
      'ja' => '$c 個のインスタンス',
      'ko' => '인스턴스 $c개',
      'de' => count == 1 ? '1 Instanz' : '$c Instanzen',
      'fr' => count == 1 ? '1 instance' : '$c instances',
      'es' => count == 1 ? '1 instancia' : '$c instancias',
      'it' => count == 1 ? '1 istanza' : '$c istanze',
      'pt' => count == 1 ? '1 instância' : '$c instâncias',
      'ru' => '$c ${_russianPlural(count, 'инстанс', 'инстанса', 'инстансов')}',
      'eo' => count == 1 ? '1 instanco' : '$c instancoj',
      _ => count == 1 ? '1 instance' : '$c instances',
    };
  }

  String _selectedInstances(int count) {
    final c = '$count';
    return switch (locale.languageCode) {
      'zh' => '选中的 $c 个实例',
      'ja' => '選択した $c 個のインスタンス',
      'ko' => '선택한 인스턴스 $c개',
      'de' => count == 1 ? '1 ausgewählte Instanz' : '$c ausgewählte Instanzen',
      'fr' =>
        count == 1 ? '1 instance sélectionnée' : '$c instances sélectionnées',
      'es' =>
        count == 1 ? '1 instancia seleccionada' : '$c instancias seleccionadas',
      'it' => count == 1 ? '1 istanza selezionata' : '$c istanze selezionate',
      'pt' =>
        count == 1 ? '1 instância selecionada' : '$c instâncias selecionadas',
      'ru' =>
        '$c ${_russianPlural(count, 'выбранный инстанс', 'выбранных инстанса', 'выбранных инстансов')}',
      'eo' => count == 1 ? '1 elektita instanco' : '$c elektitaj instancoj',
      _ => count == 1 ? '1 selected instance' : '$c selected instances',
    };
  }

  // Common actions.
  String get close => _t('关闭', 'Close');
  String get cancel => _t('取消', 'Cancel');
  String get delete => _t('删除', 'Delete');
  String get save => _t('保存', 'Save');
  String get add => _t('添加', 'Add');
  String get about => _t('关于', 'About');
  String get more => _t('更多', 'More');
  String get settings => _t('设置', 'Settings');

  // Language settings.
  String get language => _t('语言', 'Language');
  String get followSystemLanguage => _t('跟随系统', 'System');
  String get simplifiedChinese => '简体中文';
  String get english => 'English';
  String get japanese => '日本語';
  String get korean => '한국어';
  String get german => 'Deutsch';
  String get french => 'Français';
  String get spanish => 'Español';
  String get italian => 'Italiano';
  String get portuguese => 'Português';
  String get russian => 'Русский';
  String get esperanto => 'Esperanto';

  // Main app bar.
  String get switchToLightMode => _t('切换到浅色模式', 'Switch to light mode');
  String get switchToDarkMode => _t('切换到深色模式', 'Switch to dark mode');
  String openLinkFailed(String uri) =>
      _t('无法打开链接：{uri}', 'Unable to open link: {uri}', {'uri': uri});
  String get qqLoginUnavailable => _t(
    '未安装手机 QQ，或系统无法打开 QQ 登录链接。',
    'Mobile QQ is not installed or the system could not open the QQ login link.',
  );

  // About dialog.
  String get remoteAppName => _t('OlivOS 远程托盘', 'OlivOS Companion Remote');
  String get aboutTitle => kOlivOSRemoteBuild
      ? _t('关于 OlivOS 远程托盘', 'About OlivOS Companion Remote')
      : _t('关于 OlivOS Companion', 'About OlivOS Companion');
  String get aboutSubtitle =>
      _t('OlivOS 多实例托盘 客户端', 'OlivOS multi-instance tray client');
  String get aboutAttributionTitle => _t('归属', 'Attribution');
  String get aboutAttributionBody => _t(
    '本项目由 OlivOS-Team 维护，是独立的 OlivOS 生态客户端，与 '
        'OlivOS 本体分开构建和发布。本项目不修改 OlivOS 源代码。'
        'OlivOS 名称、图标及相关品牌归 OlivOS 项目及其贡献者所有。',
    'This project is maintained by OlivOS-Team as an independent client '
        'in the OlivOS ecosystem, built and released separately from OlivOS '
        'itself. This project does not modify OlivOS source code. The OlivOS '
        'name, logo, and related branding belong to the OlivOS project and '
        'its contributors.',
  );
  String get aboutLicenseTitle => _t('许可证', 'License');
  String get aboutLicensePrefix => _t(
    '本项目基于 GNU Affero General Public License v3.0（',
    'This project is released under the GNU Affero General Public License '
        'v3.0 (',
  );
  String get aboutLicenseSuffix => _t('）发布。', ').');

  /// 仅中文界面使用中文格言；其余语言均与英文界面一致使用原文。
  String get aboutMotto => _isChinese
      ? '世界是属于每一个人的。要创造一个充满逻辑并尊重每一个人的世界。'
      : 'Мир, принадлежащий всем и каждому, мир, исполненный логики '
            'и уважения к человеку.';
  String get aboutLogoLabel => _t('OlivOS 品牌图标', 'OlivOS brand logo');
  String get aboutVersionLoading => _t('版本 …', 'Version …');
  String get aboutVersionTooltip =>
      _t('查看组件版本与开源许可证', 'View component versions and open-source licenses');
  String aboutVersion(String version) =>
      _t('版本 {version}', 'Version {version}', {'version': version});

  // Component licenses page.
  String get componentLicensesTitle => _t('组件与许可证', 'Components & Licenses');
  String componentVersion(
    String version, {
    required bool isDevDependency,
    String? gitCommit,
  }) {
    final devSuffix = isDevDependency ? _t(' · 开发依赖', ' · dev dependency') : '';
    final shortCommit = gitCommit == null || gitCommit.isEmpty
        ? null
        : (gitCommit.length > 7 ? gitCommit.substring(0, 7) : gitCommit);
    final gitSuffix = shortCommit == null
        ? ''
        : _t(' · Git 提交 {shortCommit}', ' · git commit {shortCommit}', {
            'shortCommit': shortCommit,
          });
    return _t(
      '版本 {version}{devSuffix}{gitSuffix}',
      'Version {version}{devSuffix}{gitSuffix}',
      {'version': version, 'devSuffix': devSuffix, 'gitSuffix': gitSuffix},
    );
  }

  String get componentLicenseMissing =>
      _t('未找到该组件的许可证文本。', 'No license text found for this component.');
  String get componentLicenseTextTitle => _t('许可证文本', 'License text');
  String componentLoadFailed(String detail) => _t(
    '无法加载组件信息。\n{detail}',
    'Unable to load component information.\n{detail}',
    {'detail': detail},
  );

  // Third-party notices page.
  String get thirdPartyNoticesTitle => _t('第三方组件声明', 'Third-Party Notices');
  String thirdPartyNoticesLoadFailed(String detail) => _t(
    '无法加载第三方组件声明。\n{detail}',
    'Unable to load third-party notices.\n{detail}',
    {'detail': detail},
  );

  // AGPL license page.
  String get agplLicenseTitle =>
      _t('AGPL-3.0 许可证（中英对照）', 'AGPL-3.0 License (Chinese-English)');
  String agplLicenseLoadFailed(String detail) => _t(
    '无法加载 AGPL-3.0 许可证。\n{detail}',
    'Unable to load the AGPL-3.0 license.\n{detail}',
    {'detail': detail},
  );
  String get agplLicenseOpenEnglish => _t('英文原文', 'English original');

  // Instance list.
  String instancesLoadFailed(String detail) => _t(
    '读取实例失败：{detail}',
    'Failed to load instances: {detail}',
    {'detail': detail},
  );
  String get noInstancesMessage =>
      _t('还没有 OlivOS 实例', 'No OlivOS instances yet');
  String get noInstancesDescription => _t(
    '添加一个 OlivOS 实例，之后可以在这里快速切换多个实例。',
    'Add an OlivOS instance, then quickly switch between instances here.',
  );
  String get addInstance => _t('添加实例', 'Add instance');
  String get importFromClipboard => _t('从剪贴板导入', 'Import from clipboard');
  String get importOptions => _t('导入选项', 'Import options');
  String selectedCount(int count) =>
      _t('已选择 {count} 个', '{count} selected', {'count': count});
  String get noInstancesYet => _t('尚未添加实例', 'No instances yet');
  String instanceCount(int count) => _instances(count);
  String get batchMode => _t('批量模式', 'Batch mode');
  String get instancesTitle => _t('实例', 'Instances');
  String get exitBatchMode => _t('退出批量模式', 'Exit batch mode');
  String get selectMultiple => _t('批量选择', 'Select multiple');
  String get selectAll => _t('全选', 'Select all');
  String get deselectAll => _t('取消全选', 'Deselect all');
  String get reorderInstanceTooltip => _t('拖动排序', 'Drag to reorder');
  String get exportLabel => _t('导出', 'Export');
  String get exportOptions => _t('导出选项', 'Export options');
  String get exportToClipboard => _t('导出到剪贴板', 'Export to clipboard');
  String get exportAsQrCode => _t('导出为二维码', 'Export as QR code');
  String get deleteSelectedInstances =>
      _t('删除选中的实例', 'Delete selected instances');
  String get addLabel => _t('添加', 'Add');
  String get addOptions => _t('添加选项', 'Add options');
  String get addManually => _t('连接远程实例', 'Connect remote instance');
  String get fillRemoteInstance => _t('连接远程实例', 'Connect remote instance');
  String get addInstanceChoiceDescription =>
      _t('选择要添加远程实例还是本地实例', 'Choose whether to add a remote or local instance');
  String get chooseFromGallery => _t('从相册选择', 'Choose from gallery');
  String get scanQrCode => _t('扫描二维码', 'Scan QR code');
  String get selectInstancesToDelete =>
      _t('请先选择要删除的实例', 'Select instances to delete first');
  String get deleteSelectedInstancesTitle =>
      _t('删除选中实例', 'Delete selected instances');
  String deleteSelectedConfirm(int count) => _t(
    '确定删除{selectedInstances}及其本地登录信息吗？',
    'Delete {selectedInstances} and the associated local login credentials?',
    {'count': count, 'selectedInstances': _selectedInstances(count)},
  );

  String deletedInstances(int count) => _t(
    '已删除 {count} 个实例',
    'Deleted {instances}',
    {'count': count, 'instances': _instances(count)},
  );
  String deleteFailed(String detail) =>
      _t('删除失败：{detail}', 'Failed to delete: {detail}', {'detail': detail});
  String get selectInstancesToExport =>
      _t('请先选择要导出的实例', 'Select instances to export first');
  String get noInstancesToExport => _t('没有可导出的实例', 'No instances to export');
  String exportedSelectedToClipboard(int count) => _t(
    '已导出选中的 {count} 个实例到剪贴板（Base64 编码，非加密）',
    'Exported {selectedInstances} to the clipboard (Base64 encoded, not encrypted).',
    {'count': count, 'selectedInstances': _selectedInstances(count)},
  );
  String exportedAllToClipboard(int count) => _t(
    '已导出 {count} 个实例到剪贴板（Base64 编码，非加密）',
    'Exported {instances} to the clipboard (Base64 encoded, not encrypted).',
    {'count': count, 'instances': _instances(count)},
  );
  String exportedInstanceToClipboard(String name) => _t(
    '已导出「{name}」到剪贴板（Base64 编码，非加密）',
    'Exported “{name}” to the clipboard (Base64 encoded, not encrypted).',
    {'name': name},
  );
  String exportFailed(String detail) =>
      _t('导出失败：{detail}', 'Failed to export: {detail}', {'detail': detail});
  String selectedInstancesQrDescription(int count) => _t(
    '选中的实例（{count} 个）',
    '{count, plural, one {Selected instance ({count})} other {Selected instances ({count})}}',
    {'count': count},
  );
  String allInstancesQrDescription(int count) => _t(
    '全部实例（{count} 个）',
    '{count, plural, one {All instances ({count})} other {All instances ({count})}}',
    {'count': count},
  );
  String instanceQrDescription(String name) =>
      _t('实例「{name}」', 'Instance “{name}”', {'name': name});
  String qrGenerateFailed(String detail) => _t(
    '生成二维码失败：{detail}',
    'Failed to generate QR code: {detail}',
    {'detail': detail},
  );
  String readClipboardFailed(String detail) => _t(
    '读取剪贴板失败：{detail}',
    'Failed to read clipboard: {detail}',
    {'detail': detail},
  );
  String get clipboardEmpty =>
      _t('剪贴板中没有配置内容', 'No configuration found in the clipboard');
  String selectImageFailed(String detail) => _t(
    '选择图片失败：{detail}',
    'Failed to select image: {detail}',
    {'detail': detail},
  );
  String recognizeQrFailed(String detail) => _t(
    '识别二维码失败：{detail}',
    'Failed to recognize QR code: {detail}',
    {'detail': detail},
  );
  String get noQrInImage => _t('图片中没有识别到二维码', 'No QR code found in the image');
  String get importQrConfigTitle => _t('导入二维码配置', 'Import QR configuration');
  String get importFromClipboardTitle => _t('从剪贴板导入', 'Import from clipboard');
  String importFailed(String detail) =>
      _t('导入失败：{detail}', 'Failed to import: {detail}', {'detail': detail});
  String importConfirm(int count) => _t(
    '将导入 {instances}；相同地址的实例会被更新，是否继续？',
    'Import {instances}? Instances with the same address will be updated.',
    {'count': count, 'instances': _instances(count)},
  );
  String get importAction => _t('导入', 'Import');
  String importedInstances(int count) => _t(
    '已导入 {count} 个实例',
    'Imported {instances}',
    {'count': count, 'instances': _instances(count)},
  );
  String get deleteInstanceTitle => _t('删除实例', 'Delete instance');
  String deleteInstanceConfirm(String name) => _t(
    '确定删除「{name}」及其本地登录信息吗？',
    'Delete “{name}” and its local login credentials?',
    {'name': name},
  );
  String get remoteTag => _t('远程', 'Remote');
  String get autoLoginTag => _t('自动登录', 'Auto-login');
  String get editAction => _t('编辑', 'Edit');
  String get moreActions => _t('更多操作', 'More actions');

  // Instance editor.
  String get editInstanceTitle => _t('编辑实例', 'Edit instance');
  String get addInstanceTitle => _t('添加实例', 'Add instance');
  String get editInstanceDescription => _t(
    '修改远程实例的名称、WebUI 地址和登录设置。',
    'Edit the remote instance name, WebUI address, and login settings.',
  );
  String get addInstanceDescription => _t(
    '填写远程 OlivOS 实例的 WebUI 地址；自动登录会把密码保存到系统安全存储。',
    'Enter the WebUI address of a remote OlivOS instance. Auto-login stores '
        'the password in the system secure storage.',
  );
  String get nameOptionalLabel => _t('名称（可选）', 'Name (optional)');
  String get nameHint => _t('例如：家里主实例', 'e.g. Home instance');
  String get webUiAddressLabel => _t('WebUI 地址', 'WebUI address');
  String get webUiPasswordLabel => _t('WebUI 密码', 'WebUI password');
  String get passwordKeepCurrentHelper =>
      _t('留空则保留当前密码', 'Leave blank to keep the current password');
  String get passwordSecureHelper =>
      _t('自动登录时保存到系统安全存储', 'Stored in secure storage for auto-login');
  String get autoLoginTitle => _t('自动登录', 'Auto-login');
  String get autoLoginSubtitle =>
      _t('启动时预登录并注入登录凭据', 'Pre-login at startup and inject credentials');
  String get invalidUrlError => _t(
    '请输入有效地址，例如 http://192.168.1.10:20480',
    'Enter a valid address, for example http://192.168.1.10:20480',
  );
  String get autoLoginPasswordRequiredError => _t(
    '勾选自动登录时请填写密码，或关闭自动登录',
    'Enter a password for auto-login, or turn auto-login off',
  );
  String saveFailed(String detail) =>
      _t('保存失败：{detail}', 'Failed to save: {detail}', {'detail': detail});

  // QR dialog and scanner.
  String get qrTooLargeTitle => _t('无法生成二维码', 'Unable to generate QR code');
  String get qrTooLargeMessage => _t(
    '配置内容超过二维码容量。请改用“导出到剪贴板”，或减少实例数量后重试。',
    'The configuration exceeds the QR code capacity. Use “Export to '
        'clipboard” instead, or reduce the number of instances and try again.',
  );
  String get qrSaved => _t('二维码已保存', 'QR code saved');
  String qrSaveFailed(String detail) => _t(
    '保存二维码失败：{detail}',
    'Failed to save QR code: {detail}',
    {'detail': detail},
  );
  String get qrExportTitle => _t('导出二维码', 'Export QR code');
  String get qrSemanticsLabel =>
      _t('实例配置二维码', 'Instance configuration QR code');
  String get qrScanInstruction => _t(
    '用 OlivOS Companion 手机端扫描此二维码导入配置。',
    'Scan this QR code with OlivOS Companion on your phone to import the '
        'configuration.',
  );
  String get qrSecretWarning => _t(
    '二维码包含自动登录密码，请仅用于自己的设备。',
    'The QR code contains auto-login passwords. Use it only on your own '
        'devices.',
  );
  String get qrSaveLocally => _t('保存到本地', 'Save locally');
  String get qrScannerTitle => _t('扫描二维码', 'Scan QR code');
  String get qrScannerInstruction => _t(
    '将 OlivOS Companion 导出的二维码放入框内',
    'Place a QR code exported from OlivOS Companion inside the frame',
  );
  String get qrCameraError => _t(
    '无法打开相机，请检查相机权限后重试。',
    'Unable to open the camera. Check camera permissions and try again.',
  );
  String get pngImageFileType => _t('PNG 图片', 'PNG image');

  // WebView.
  String autoLoginFailed(String detail) {
    final normalized = detail.trim();
    final hasPunctuation = _isChinese
        ? normalized.endsWith('。') ||
              normalized.endsWith('！') ||
              normalized.endsWith('？') ||
              normalized.endsWith('.') ||
              normalized.endsWith('!') ||
              normalized.endsWith('?')
        : normalized.endsWith('.') ||
              normalized.endsWith('!') ||
              normalized.endsWith('?');
    final separator = hasPunctuation ? '' : (_isChinese ? '。' : '.');
    return _t(
      '自动登录失败：{detail}{separator}已回退到 WebUI 登录页。',
      'Auto-login failed: {detail}{separator} Falling back to the WebUI login page.',
      {'detail': normalized, 'separator': separator},
      '@autoLoginFailed',
    );
  }

  String pageLoadFailed(String detail) => _t(
    '页面加载失败：{detail}',
    'Failed to load page: {detail}',
    {'detail': detail},
  );
  String get back => _t('返回', 'Back');
  String get refresh => _t('刷新', 'Refresh');
  String get showWebViewControls => _t('展开操作按钮', 'Show controls');

  // Startup.
  String get startupAnimationLabel =>
      _t('OlivOS Companion 启动动画', 'OlivOS Companion launch animation');

  // Local instances.
  String get addLocalInstance => _t('创建本地实例', 'Create local instance');
  String get localTag => _t('本地', 'Local');
  String get localAutoStartTag => _t('自动启动', 'Auto start');
  String get localStatusStopped => _t('已停止', 'Stopped');
  String get localStatusWaiting => _t('等待中', 'Waiting');
  String get localStatusPreparing => _t('准备中', 'Preparing');
  String get localStatusStarting => _t('启动中', 'Starting');
  String get localStatusRunning => _t('运行中', 'Running');
  String get localStatusStopping => _t('停止中', 'Stopping');
  String get localStatusError => _t('异常', 'Error');
  String get startLocal => _t('启动', 'Start');
  String get stopLocal => _t('停止', 'Stop');
  String get localRenameAction => _t('重命名', 'Rename');
  String get localRenameTitle => _t('重命名实例', 'Rename instance');
  String get localRenameFieldLabel => _t('实例名称', 'Instance name');
  String get localRenameEmptyError =>
      _t('实例名称不能为空', 'Instance name must not be empty');
  String get localCreateTitle => _t('创建本地实例', 'Create local instance');
  String get localRuntimeModeLabel => _t('运行方式', 'Runtime');
  String get localRuntimeModeSource => _t('源码', 'Source');
  String get localRuntimeModeRelease => _t('发布成品（CLI）', 'Release build (CLI)');
  String get localRuntimeModeReleaseHint => _t(
    '使用所选版本的 GitHub Release CLI 成品（内置 Python 与依赖），无需下载源码和配置 Python；不支持包管理。',
    'Uses the selected GitHub Release CLI build (bundled Python and '
        'dependencies) without source or Python setup; package management is '
        'unavailable.',
  );
  String get localReleaseAssetsUnsupported => _t(
    '当前平台不支持发布成品运行方式',
    'Release build runtime is not supported on this platform',
  );
  String get localUpdateReleaseDescription => _t(
    '选择新版本将重新下载并校验 CLI 发布成品，实例数据保持不变。',
    'Selecting a new version downloads and verifies the CLI release build. '
        'Instance data is preserved.',
  );
  String get localUpdateModeSwitchDescription => _t(
    '切换运行方式会下载并校验目标版本对应的运行文件，实例数据保持不变。',
    'Switching runtime downloads and verifies the selected version files. '
        'Instance data is preserved.',
  );
  String get localCreateDescription => _t(
    '从 GitHub 下载所选版本的 OlivOS 源码，并创建独立的 Python 环境与数据目录。',
    'Download the selected OlivOS version from GitHub and create an '
        'isolated Python environment and data directory.',
  );
  String get localCreateReleaseDescription => _t(
    '从 GitHub 下载所选版本的 OlivOS CLI 发布成品并创建独立数据目录，无需下载源码或配置 Python。',
    'Download the selected OlivOS CLI release build from GitHub and create an '
        'isolated data directory without source or Python setup.',
  );
  String get localNameLabel => _t('实例名称（可选）', 'Instance name (optional)');
  String get localTagLabel => _t('OlivOS 版本', 'OlivOS version');
  String get localTagsLoading => _t('正在获取版本列表…', 'Loading versions…');
  String localTagsFailed(String detail) => _t(
    '获取版本列表失败：{detail}',
    'Failed to load versions: {detail}',
    {'detail': detail},
  );
  String get localUpdateLoadTimeout => _t(
    '获取版本列表超时，请检查网络后重试。',
    'Timed out fetching versions. Check your network and try again.',
  );
  String get localRollingVersionHint => _t(
    'main 分支为滚动版本，将拉取最新提交；稳定性可能低于正式版本。',
    'The main branch is a rolling version that fetches the latest commit; '
        'it may be less stable than formal releases.',
  );
  String localRollingVersionLatest(String shortSha) => _t(
    'main · 滚动（最新 {shortSha}）',
    'main · Rolling (latest {shortSha})',
    {'shortSha': shortSha},
  );
  String localRollingVersionPinned(String shortSha) => _t(
    'main · 滚动（导出时 {shortSha}）',
    'main · Rolling (exported {shortSha})',
    {'shortSha': shortSha},
  );
  String localRollingVersionLabel(String shortSha) =>
      _t('main（{shortSha}）', 'main ({shortSha})', {'shortSha': shortSha});
  String get localRollingUpToDate =>
      _t('当前已是 main 分支最新提交', 'Already on the latest main commit');
  String localRollingUpdateAvailable(String oldSha, String newSha) => _t(
    'main 分支有新提交：{oldSha} → {newSha}',
    'New commit on main: {oldSha} → {newSha}',
    {'oldSha': oldSha, 'newSha': newSha},
  );
  String localRollingFetchFailed(String detail) => _t(
    '获取 main 分支信息失败：{detail}',
    'Failed to load the main branch: {detail}',
    {'detail': detail},
  );
  String get localRollingOnlySource => _t(
    'main 分支滚动版本仅支持源码运行方式',
    'The rolling main branch is only supported in source mode',
  );
  String localRollingCommitUnavailable(String shortSha) => _t(
    '导出时的 main 提交 {shortSha} 不可用，请选择其他版本',
    'The exported main commit {shortSha} is unavailable; choose another version',
    {'shortSha': shortSha},
  );
  String get localRetry => _t('重试', 'Retry');
  String get localPythonLabel => _t('Python 运行时', 'Python runtime');
  String get localRuntimeVersionLabel => _t('运行时版本', 'Runtime version');
  String get localPythonRuntimeCpython => _t('CPython', 'CPython');
  String get localPythonRuntimePypy => _t('PyPy', 'PyPy');
  String localManagedPython(String version) => _t(
    '托管 Python {version}',
    'Managed Python {version}',
    {'version': version},
  );
  String localManagedPypy(String version) => _t(
    '托管 PyPy {version}（实验性）',
    'Managed PyPy {version} (experimental)',
    {'version': version},
  );
  String get localUseSystemPython => _t('使用系统 Python', 'Use system Python');
  String get localSystemPythonPath => _t('系统 Python 路径', 'System Python path');
  String get localPortLabel => _t('本地端口（可选）', 'Local port (optional)');
  String get localPortInvalid =>
      _t('端口必须是 1–65535 的整数', 'Port must be an integer between 1 and 65535');
  String get localInstanceDirLabel => _t('实例数据目录', 'Instance data directory');
  String get localTakeoverResetHint => _t(
    '检测到已有实例数据，启动时将重置 WebUI 密码',
    'Existing instance data detected; the WebUI password will be reset on startup',
  );
  String get chooseDirectory => _t('选择目录', 'Choose directory');
  String get resetToDefaultDirectory =>
      _t('恢复默认目录', 'Reset to default directory');
  String directoryPickFailed(String detail) => _t(
    '选择目录失败：{detail}',
    'Failed to choose directory: {detail}',
    {'detail': detail},
  );
  String get localCreateAction => _t('创建', 'Create');
  String get localPreparingInstance =>
      _t('正在准备本地实例…', 'Preparing local instance…');
  String localCreateFailed(String detail) => _t(
    '创建本地实例失败：{detail}',
    'Failed to create local instance: {detail}',
    {'detail': detail},
  );
  String get localStartingInstance =>
      _t('正在启动本地实例…', 'Starting local instance…');
  String get localWaitingInstance =>
      _t('实例正在等待启动，请稍候', 'The instance is waiting to start. Please wait.');
  String localDeployingTitle(String name) =>
      _t('正在部署 {name}', 'Deploying {name}', {'name': name});
  String get localDeployProgressOverall => _t('总体进度', 'Overall progress');
  String get localDeployProgressCurrent => _t('当前步骤', 'Current step');
  String localDeployProgressCount(int done, int total) => _t(
    '已完成 {done}/{total} 步',
    '{done} of {total} steps done',
    {'done': done, 'total': total},
  );
  String get localDeployStepDownloadSource =>
      _t('下载 OlivOS', 'Download OlivOS');
  String get localDeployStepDownloadRelease =>
      _t('下载发布成品', 'Download release build');
  String get localDeployStepExportData => _t('导出运行数据', 'Export runtime data');
  String get localDeployStepImportData => _t('导入运行数据', 'Import runtime data');
  String get localDeployStepPrepareUv => _t('准备 uv', 'Prepare uv');
  String get localDeployStepDownloadPython =>
      _t('下载 Python', 'Download Python');
  String get localDeployStepCreateVenv =>
      _t('创建虚拟环境（pip）', 'Create virtual environment (pip)');
  String get localDeployStepInstallDependencies =>
      _t('安装依赖', 'Install dependencies');
  String get localDeployStepStartInstance => _t('启动实例', 'Start instance');
  String get localDeployStepPending => _t('等待中', 'Pending');
  String get localDeployStepActive => _t('进行中', 'In progress');
  String get localDeployStepDone => _t('已完成', 'Done');
  String get localDeployStepFailed => _t('失败', 'Failed');
  String get exportRunDataAction => _t('导出运行数据', 'Export runtime data');
  String get exportRunDataTitle => _t('导出运行数据', 'Export runtime data');
  String get exportDataSensitiveWarning => _t(
    '压缩包包含账号与插件配置等敏感信息，请妥善保管。',
    'The archive contains sensitive configuration such as accounts and plugin '
        'settings. Keep it safe.',
  );
  String get exportStopConfirmMessage => _t(
    '实例正在运行，导出前需要先停止，是否停止并继续？',
    'The instance is running and must be stopped before exporting. Stop and '
        'continue?',
  );
  String get exportStopAndContinue => _t('停止并导出', 'Stop and export');
  String exportDataDone(String path) =>
      _t('已导出到：{path}', 'Exported to: {path}', {'path': path});
  String exportDataFailed(String detail) => _t(
    '导出运行数据失败：{detail}',
    'Failed to export runtime data: {detail}',
    {'detail': detail},
  );
  String get importDataPackage => _t('从数据包导入', 'Import from data package');
  String get importDataTitle => _t('从数据包导入', 'Import from data package');
  String importDataInspectFailed(String detail) => _t(
    '读取数据包失败：{detail}',
    'Failed to read data package: {detail}',
    {'detail': detail},
  );
  String importDataSummary(int files, String size) => _t(
    '数据包包含 {files} 个文件，解压后约 {size}',
    'Data package contains {files} files, about {size} extracted',
    {'files': files, 'size': size},
  );
  String get importDataTagUnavailable => _t(
    '清单中的版本当前不可用，请重新选择。',
    'The version recorded in the package is unavailable. Choose another one.',
  );
  String get importDataPortHint => _t(
    '留空则自动分配可用端口',
    'Leave empty to assign an available port automatically',
  );
  String get importDataTargetNonEmpty => _t(
    '目标实例目录不是空目录，请选择新的空目录或恢复默认目录。',
    'The target instance directory is not empty. Choose a new empty directory '
        'or reset to the default directory.',
  );
  String get importDataAuthResetHint => _t(
    '导入后会生成新的实例密码并重置 WebUI 登录凭据。',
    'A new instance password is generated and WebUI credentials are reset '
        'after import.',
  );
  String get importDataConfirm => _t('导入', 'Import');
  String importDataDone(String name) =>
      _t('已导入实例 {name}', 'Imported instance {name}', {'name': name});
  String importDataFailed(String detail) => _t(
    '导入数据包失败：{detail}',
    'Failed to import data package: {detail}',
    {'detail': detail},
  );
  String get fileManagerTitle => _t('文件管理器', 'File manager');
  String fileManagerRootPath(String path) =>
      _t('当前根目录：{path}', 'Current root: {path}', {'path': path});
  String get fileManagerShortcuts => _t('快捷入口', 'Shortcuts');
  String get fileManagerRootUserdata => _t('userdata', 'userdata');
  String get fileManagerRootLocalRoot => _t('本地数据', 'Local data');
  String get fileManagerRootSources => _t('源码', 'Sources');
  String get fileManagerRootInstances => _t('实例', 'Instances');
  String get fileManagerRootRuntimes => _t('运行时', 'Runtimes');
  String get fileManagerRootCache => _t('缓存', 'Cache');
  String get fileManagerRefresh => _t('刷新', 'Refresh');
  String get fileManagerUp => _t('上级目录', 'Parent folder');
  String get fileManagerNewFolder => _t('新建文件夹', 'New folder');
  String get fileManagerFolderNameLabel => _t('文件夹名称', 'Folder name');
  String get fileManagerCreate => _t('创建', 'Create');
  String get fileManagerRenameFieldLabel => _t('新名称', 'New name');
  String get fileManagerDeleteTitle => _t('删除确认', 'Delete');
  String fileManagerDeleteConfirm(String path) =>
      _t('确定要删除“{path}”吗？', 'Delete "{path}"?', {'path': path});
  String get fileManagerDeleteDirectoryWarning => _t(
    '非空文件夹会被递归删除，且无法恢复。',
    'Non-empty folders are deleted recursively and cannot be recovered.',
  );
  String get fileManagerCriticalWarning => _t(
    '该路径可能对应实例列表中的配置或源码，修改后可能导致实例无法使用。',
    'This path may belong to an instance in the list or its source; changes '
        'may break instances.',
  );
  String get fileManagerProtectedHint => _t(
    '应用关键文件，仅可浏览、预览或下载',
    'Application-critical file; browse, preview or download only',
  );
  String get fileManagerLoadFailed => _t('读取目录失败', 'Failed to load directory');
  String get fileManagerEmptyDirectory => _t('此文件夹为空', 'This folder is empty');
  String get fileManagerUpload => _t('上传文件', 'Upload files');
  String get fileManagerUploading => _t('正在上传…', 'Uploading…');
  String get fileManagerUploadConflictTitle =>
      _t('存在同名文件', 'Files already exist');
  String fileManagerUploadConflictMessage(int count) => _t(
    '{count} 个文件与目标目录中的文件同名，如何处理？',
    '{count} files already exist in the destination. What do you want to do?',
    {'count': count},
  );
  String get fileManagerOverwrite => _t('覆盖', 'Overwrite');
  String get fileManagerAutoRename => _t('自动重命名', 'Auto rename');
  String get fileManagerSkip => _t('跳过', 'Skip');
  String fileManagerUploadSummary(int uploaded, int skipped) => skipped > 0
      ? _t(
          '已上传 {uploaded} 个文件，跳过 {skipped} 个冲突文件',
          'Uploaded {uploaded} files, skipped {skipped} conflicts',
          {'uploaded': uploaded, 'skipped': skipped},
        )
      : _t('已上传 {uploaded} 个文件', 'Uploaded {uploaded} files', {
          'uploaded': uploaded,
        });
  String get fileManagerDownload => _t('下载', 'Download');
  String get fileManagerDownloadFolder => _t('打包下载', 'Download as ZIP');
  String get fileManagerDownloading => _t('正在下载…', 'Downloading…');
  String fileManagerDownloaded(String path) =>
      _t('已保存到：{path}', 'Saved to: {path}', {'path': path});
  String get fileManagerOpen => _t('打开', 'Open');
  String get fileManagerDetails => _t('详情', 'Details');
  String get fileManagerCopy => _t('复制', 'Copy');
  String get fileManagerCopied => _t('已复制到剪贴板', 'Copied to clipboard');
  String get fileManagerPreviewLoading => _t('正在加载预览…', 'Loading preview…');
  String fileManagerPreviewLoadFailed(String detail) =>
      _t('无法预览：{detail}', 'Cannot preview: {detail}', {'detail': detail});
  String fileManagerTextTruncated(String size) => _t(
    '文件过大，仅显示前 {size}',
    'File is too large; showing the first {size}',
    {'size': size},
  );
  String get fileManagerImageLoadFailed => _t(
    '图片无法显示，可能已损坏或格式不受支持',
    'Unable to display the image; it may be corrupted or unsupported',
  );
  String get fileManagerFileSize => _t('大小', 'Size');
  String get fileManagerModified => _t('修改时间', 'Modified');
  String get fileManagerFileType => _t('类型', 'Type');
  String get fileManagerOpenWithSystem =>
      _t('使用系统播放器打开', 'Open with system player');
  String get fileManagerMediaHint => _t(
    '音频与视频将通过系统默认播放器打开，不在应用内播放。',
    'Audio and video open in the system default player.',
  );
  String fileManagerOpenExternalFailed(String detail) => _t(
    '无法打开文件：{detail}',
    'Unable to open file: {detail}',
    {'detail': detail},
  );
  String get fileManagerUnsupportedPreview => _t(
    '此类型文件不支持应用内预览，可下载后使用其他应用打开。',
    'In-app preview is not available for this file type. Download it to open '
        'with another app.',
  );
  String get fileManagerKindImage => _t('图片', 'Image');
  String get fileManagerKindText => _t('文本', 'Text');
  String get fileManagerKindAudio => _t('音频', 'Audio');
  String get fileManagerKindVideo => _t('视频', 'Video');
  String get fileManagerKindOther => _t('文件', 'File');
  String fileManagerFolderCreated(String name) =>
      _t('已创建文件夹 {name}', 'Created folder {name}', {'name': name});
  String fileManagerRenamedTo(String name) =>
      _t('已重命名为 {name}', 'Renamed to {name}', {'name': name});
  String fileManagerDeleted(String name) =>
      _t('已删除 {name}', 'Deleted {name}', {'name': name});
  String localStartFailed(String detail) => _t(
    '启动本地实例失败：{detail}',
    'Failed to start local instance: {detail}',
    {'detail': detail},
  );
  String localStopFailed(String detail) => _t(
    '停止本地实例失败：{detail}',
    'Failed to stop local instance: {detail}',
    {'detail': detail},
  );
  String get localStopped => _t('已停止本地实例', 'Local instance stopped');
  String get localExportUnsupported =>
      _t('本地实例不支持导出为配置', 'Local instances cannot be exported');
  String get generalSettings => _t('通用', 'General');
  String get generalSettingsTitle => _t('通用设置', 'General settings');
  String get generalStartupSection => _t('启动', 'Startup');
  String get generalDisplaySection => _t('显示', 'Display');
  String get showInstanceAddressLabel => _t('显示实例地址', 'Show instance address');
  String get showInstanceAddressSubtitle =>
      _t('在主页的实例卡片上显示 WebUI 地址', 'Show the WebUI address on instance cards');
  String generalSettingsLoadFailed(String detail) => _t(
    '读取通用设置失败：{detail}',
    'Failed to load general settings: {detail}',
    {'detail': detail},
  );
  String get localSettingsTitle => _t('本地实例设置', 'Local instance settings');
  String get localInstancesMenuLabel => _t('本地实例', 'Local instances');
  String get localPathsSection => _t('目录', 'Directories');
  String get localSourcesDirLabel => _t('源码目录', 'Sources directory');
  String get localInstancesDirLabel => _t('实例数据目录', 'Instances directory');
  String get localRuntimeDirLabel => _t('运行时目录', 'Runtime directory');
  String get localCacheDirLabel => _t('缓存目录', 'Cache directory');
  String localDefaultPathHint(String path) =>
      _t('默认：{path}', 'Default: {path}', {'path': path});
  String localDefaultRootHint(String path) =>
      _t('默认根目录：{path}', 'Default root: {path}', {'path': path});
  String get networkSection => _t('网络', 'Network');
  String get proxyModeLabel => _t('代理模式', 'Proxy mode');
  String get proxyFollowSystem => _t('跟随系统', 'Follow system');
  String get proxyDirect => _t('直连', 'Direct');
  String get proxyManual => _t('指定代理', 'Custom proxy');
  String get proxyUrlLabel => _t('代理地址', 'Proxy URL');
  String get proxyBypassLabel =>
      _t('绕过地址（逗号分隔）', 'Bypass hosts (comma separated)');
  String get downloadSourceLabel => _t('下载源', 'Download route');
  String get downloadDirectLabel => _t('GitHub 直连', 'GitHub direct');
  String get pythonDownloadsSection => _t('Python 相关下载', 'Python downloads');
  String get pypiMirrorLabel => _t('PyPI 镜像站', 'PyPI mirror');
  String get pypiMirrorHint => _t(
    '安装 Python 依赖与包时使用的 PyPI 源；也可配合下方代理配置走代理。',
    'PyPI index used for dependencies and packages; the proxy settings below '
        'apply as well.',
  );
  String get pypiMirrorCustom => _t('自定义', 'Custom');
  String get pypiMirrorUrlLabel => _t('PyPI 镜像地址', 'PyPI index URL');
  String get pypiMirrorInvalid =>
      _t('PyPI 镜像地址必须以 https:// 开头', 'PyPI mirror must be an https:// URL');
  String get androidBuiltInPython => _t(
    'Android 完整版使用应用内置的 Python 3.10 与固定依赖环境',
    'The Android full build uses its bundled Python 3.10 and fixed dependencies',
  );
  String get githubDownloadsSection => _t('GitHub 相关下载', 'GitHub downloads');
  String get githubDownloadsHint => _t(
    'GitHub API 与版本归档使用同一组下载源和代理站。',
    'GitHub API and version archives share these routes and stations.',
  );
  String get proxyStationsLabel => _t('代理站', 'Proxy stations');
  String get addProxyStation => _t('添加代理站', 'Add proxy station');
  String get proxyStationNameLabel => _t('名称', 'Name');
  String get proxyStationUrlLabel => _t('地址（https://）', 'URL (https://)');
  String get proxyStationTypeLabel => _t('类型', 'Type');
  String get proxyStationTypePrefix => _t('前缀拼接', 'Prefix');
  String get proxyStationTypeTemplate => _t('模板', 'Template');
  String get deleteProxyStation => _t('删除代理站', 'Remove proxy station');
  String get proxyStationInvalid =>
      _t('请填写名称和 https:// 开头的地址', 'Enter a name and an https:// URL');
  String get autoFallbackLabel => _t('失败自动回退', 'Automatic fallback');
  String get speedTestAction => _t('测速', 'Test speed');
  String get speedTestRunning => _t('正在测速…', 'Testing speed…');
  String get speedTestFastest => _t('最快', 'Fastest');
  String get speedTestUse => _t('选用', 'Use');
  String speedTestSummary(int milliseconds, double kilobytesPerSecond) => _t(
    '{milliseconds} ms · {kilobytesPerSecond} KB/s',
    '{milliseconds} ms · {kilobytesPerSecond} KB/s',
    {
      'milliseconds': milliseconds,
      'kilobytesPerSecond': kilobytesPerSecond.toStringAsFixed(0),
    },
  );
  String speedTestUnavailable(String detail) =>
      _t('不可用：{detail}', 'Unavailable: {detail}', {'detail': detail});
  String get proxySettingsSection => _t('代理设置', 'Proxy settings');
  String get downloadSettingsTitle => _t('下载设置', 'Download settings');
  String get downloadSettingsMenuLabel => _t('下载', 'Downloads');
  String get sourceUpdateSection => _t('更新', 'Updates');
  String get sourceChannelLabel => _t('更新渠道', 'Update channel');
  String get sourceChannelStable => _t('稳定版（正式 tag）', 'Stable (formal tags)');
  String get sourceChannelBeta => _t('测试版（预发布 tag）', 'Beta (pre-release tags)');
  String get sourceChannelRolling =>
      _t('滚动版（main 分支）', 'Rolling (main branch)');
  String get autoCheckUpdatesLabel =>
      _t('自动检查版本更新', 'Check for updates automatically');
  String get localPackagesAction => _t('包管理', 'Packages');
  String get localLogsAction => _t('查看日志', 'View logs');
  String get localUpdateSourceAction => _t('切换版本', 'Switch version');
  String localPackageManagerTitle(String name) =>
      _t('包管理 - {name}', 'Packages - {name}', {'name': name});
  String localLogsTitle(String name) =>
      _t('{name} 的日志', '{name} logs', {'name': name});
  String get localPackagesLoading =>
      _t('正在读取已安装包…', 'Loading installed packages…');
  String localPackagesLoadFailed(String detail) => _t(
    '读取包列表失败：{detail}',
    'Failed to load packages: {detail}',
    {'detail': detail},
  );
  String get localInstallPackageLabel =>
      _t('包名或 包名==版本', 'Package or package==version');
  String get localInstallAction => _t('安装', 'Install');
  String localUninstallConfirm(String name) => _t(
    '确定从该实例环境卸载 {name}？',
    'Uninstall {name} from this environment?',
    {'name': name},
  );
  String get localUpgradeAction => _t('升级', 'Upgrade');
  String get localUninstallAction => _t('卸载', 'Uninstall');
  String get localExportRequirements =>
      _t('导出 requirements', 'Export requirements');
  String get localRequirementsCopied =>
      _t('已将 requirements.txt 复制到剪贴板', 'requirements.txt copied');
  String get localRebuildEnv => _t('重建环境', 'Rebuild environment');
  String get localRebuildEnvConfirm => _t(
    '重建会删除当前 venv 并重新安装依赖，确定继续？',
    'Rebuilding deletes the current venv and reinstalls dependencies. Continue?',
  );
  String get localRebuildEnvDone => _t('环境已重建', 'Environment rebuilt');
  String localRebuildEnvFailed(String detail) => _t(
    '重建环境失败：{detail}',
    'Failed to rebuild environment: {detail}',
    {'detail': detail},
  );
  String localPackageActionFailed(String detail) =>
      _t('操作失败：{detail}', 'Operation failed: {detail}', {'detail': detail});
  String get localPackageActionDone => _t('操作完成', 'Done');
  String localVenvSize(String size) =>
      _t('venv 占用：{size}', 'venv size: {size}', {'size': size});
  String localPythonExecutable(String path) =>
      _t('Python：{path}', 'Python: {path}', {'path': path});
  String get localLogsEmpty => _t('暂无日志', 'No logs yet');
  String get localRefresh => _t('刷新', 'Refresh');
  String localCurrentTag(String tag) =>
      _t('当前版本：{tag}', 'Current version: {tag}', {'tag': tag});
  String localUpdateSourceTitle(String name) =>
      _t('切换版本 - {name}', 'Switch version - {name}', {'name': name});
  String get localUpdateSourceDescription => _t(
    '选择新的版本或 Python 运行时会重新下载校验并安装依赖，实例数据保持不变。',
    'Selecting a new version or Python runtime downloads, verifies and '
        'reinstalls dependencies. Instance data is preserved.',
  );
  String get localUpdateAndroidDescription => _t(
    '选择新的版本会重新下载并校验源码快照，实例数据保持不变。',
    'Selecting a new version downloads and verifies the source snapshot. '
        'Instance data is preserved.',
  );
  String get localUpdateAction => _t('更新', 'Update');
  String localUpdateDone(String tag) =>
      _t('版本已更新到 {tag}', 'Updated to {tag}', {'tag': tag});
  String get localUpdateNoChange => _t('当前已是最新版本', 'Already up to date');
  String localUpdateFailed(String detail) =>
      _t('更新失败：{detail}', 'Failed to update: {detail}', {'detail': detail});
  String get localUpdateNoStableTag => _t(
    '当前没有可用的正式 tag（stable），请切换更新渠道或选择测试 tag。',
    'No formal stable tag is available. Switch the update channel or pick a '
        'beta tag.',
  );
  String get localUpdateNoTags => _t('没有可用的版本', 'No versions available');
  String get localBetaTagBadge => _t('测试版', 'Beta');
  String get localRollingTagBadge => _t('滚动', 'Rolling');
  String localUpdateAvailable(String tag) => _t(
    '有可用的 OlivOS 更新：{tag}',
    'OlivOS update available: {tag}',
    {'tag': tag},
  );
  String localUpdateAvailableRolling(String shortSha) => _t(
    '有可用的 OlivOS 更新：main（{shortSha}）',
    'OlivOS update available: main ({shortSha})',
    {'shortSha': shortSha},
  );
  String get localUpdateView => _t('查看', 'View');
  String get trayTooltip => _t('OlivOS 托盘', 'OlivOS Companion');
  String get trayShowWindow => _t('显示主窗口', 'Show window');
  String get trayOpenNewWindow => _t('打开新窗口', 'Open new window');
  String get trayExit => _t('退出', 'Quit');
  String trayStartInstance(String name) =>
      _t('启动 {name}', 'Start {name}', {'name': name});
  String trayStopInstance(String name) =>
      _t('停止 {name}', 'Stop {name}', {'name': name});
  String get exitPromptTitle =>
      _t('退出 OlivOS Companion', 'Quit OlivOS Companion');
  String exitPromptMessage(int count) => _t(
    '有 {count} 个本地 OlivOS 实例正在运行。退出时是停止它们还是保留运行？',
    '{count} local OlivOS instance(s) are running. Stop them or keep them running?',
    {'count': count},
  );
  String get exitStopAndQuit => _t('停止并退出', 'Stop and quit');
  String get exitKeepRunning => _t('保留运行并退出', 'Keep running and quit');
  String get generalUpdateSection => _t('更新', 'Updates');
  String get autoCheckAppUpdatesLabel =>
      _t('启动时自动检查软件更新', 'Check for app updates on startup');
  String get autoCheckAppUpdatesSubtitle => _t(
    '在后台静默查询新版本，有新版本时通过角标提示',
    'Check silently in the background and show a badge when an update is '
        'available',
  );
  String get appUpdateMenuLabel => _t('更新', 'Updates');
  String get appUpdateDialogTitle => _t('软件更新', 'Software update');
  String appUpdateCurrentVersion(String version) =>
      _t('当前版本：{version}', 'Current version: {version}', {'version': version});
  String get appUpdateLatestVersionLabel => _t('远端最新版本', 'Latest version');
  String get appUpdateChannelLabel => _t('更新渠道', 'Update channel');
  String get appUpdateChannelStable => _t('正式版', 'Stable');
  String get appUpdateChannelBeta => _t('测试版', 'Beta');
  String get appUpdateChecking => _t('正在检查更新…', 'Checking for updates…');
  String get appUpdateCheckAction => _t('检查更新', 'Check for updates');
  String get appUpdateUpToDate =>
      _t('当前已是最新版本', 'You are using the latest version');
  String appUpdateAvailable(String version) => _t(
    '发现新版本 {version}',
    'New version {version} is available',
    {'version': version},
  );
  String get appUpdateNoRelease =>
      _t('当前渠道暂无可用的发布版本', 'No releases available for this channel');
  String appUpdateCheckFailed(String detail) => _t(
    '检查更新失败：{detail}',
    'Failed to check for updates: {detail}',
    {'detail': detail},
  );
  String get appUpdateReleaseNotes => _t('更新说明', 'Release notes');
  String get appUpdateOpenReleases => _t('前往 Releases', 'Open Releases');
  String appUpdateDownloadPortablePrompt(String version) => _t(
    '发现新版本 {version}，是否下载新版本？',
    'New version {version} is available. Download it now?',
    {'version': version},
  );
  String get appUpdateDownloadAction => _t('下载新版本', 'Download');
  String get appUpdateDownloading => _t('正在下载更新…', 'Downloading update…');
  String appUpdateDownloadFailed(String detail) => _t(
    '下载更新失败：{detail}',
    'Failed to download update: {detail}',
    {'detail': detail},
  );
  String get appUpdateInstallerReady =>
      _t('安装包已下载并校验完成', 'Installer downloaded and verified');
  String get appUpdateOpenInstaller => _t('打开安装向导', 'Open installer');
  String get appUpdateInstallerOpened => _t(
    '已打开安装向导，请按向导提示完成安装',
    'Installer opened. Follow the installer steps to finish.',
  );
  String appUpdateInstallerFailed(String detail) => _t(
    '无法打开安装向导：{detail}',
    'Unable to open installer: {detail}',
    {'detail': detail},
  );
  String get appUpdateInstallApk => _t('安装更新', 'Install update');
  String get appUpdateInstallApkOpened =>
      _t('已打开系统安装器，请确认安装', 'System installer opened. Confirm to install.');
  String appUpdateInstallFailed(String detail) => _t(
    '无法启动系统安装器：{detail}',
    'Unable to start system installer: {detail}',
    {'detail': detail},
  );
  String get appUpdateMissingAsset => _t(
    '该版本缺少适用于当前平台的安装包',
    'This version has no package for the current platform',
  );
  String get appUpdateOnlyNotice => _t(
    '请前往 GitHub Releases 下载并安装新版本',
    'Download and install the new version from GitHub Releases',
  );
  String appUpdateExternalOpenFailed(String detail) => _t(
    '无法打开外部链接：{detail}',
    'Unable to open external link: {detail}',
    {'detail': detail},
  );
  String get generalClosingSection => _t('关闭行为', 'Closing behavior');
  String get closeLastWindowAskLabel =>
      _t('关闭最后一个窗口时询问', 'Ask when closing the last window');
  String get closeLastWindowAskSubtitle =>
      _t('可选择退出 OlivOS 或最小化到托盘', 'Choose to quit OlivOS or minimize to tray');
  String get closeLastWindowActionLabel =>
      _t('不询问时的操作', 'Action when not asking');
  String get closeLastWindowActionMinimize => _t('最小化到托盘', 'Minimize to tray');
  String get closeLastWindowActionExit => _t('退出 OlivOS', 'Quit OlivOS');
  String get closeLastWindowTitle => _t('关闭最后一个窗口', 'Close the last window');
  String get closeLastWindowMessage => _t(
    '是否退出 OlivOS 并关闭托盘？选择“最小化到托盘”可让本地实例继续在后台运行。',
    'Quit OlivOS and close the tray icon? Choose "Minimize to tray" to keep '
        'local instances running in the background.',
  );
  String get closeLastWindowDontAskAgain =>
      _t('下次不再询问（记住本次选择）', "Don't ask again (remember this choice)");
  String get launchAtStartupLabel => _t('开机自启动', 'Launch at startup');
  String get launchAtStartupSubtitle =>
      _t('随系统登录自动启动 OlivOS 托盘', 'Launch OlivOS Companion when you sign in');
  String get trayMenuUnavailable =>
      _t('当前环境不支持系统托盘', 'System tray is unavailable');

  // Android fixed local directories.
  String localRootDirectoryHint(String path) =>
      _t('当前根目录：{path}', 'Current root: {path}', {'path': path});
  String get localRootDirectoryUnknown =>
      _t('当前根目录暂不可用', 'Current root unavailable');

  // Local instance WebUI port.
  String get localChangePortAction => _t('修改端口', 'Change port');
  String get localChangePortTitle => _t('修改端口', 'Change port');
  String get localChangePortFieldLabel => _t('本地端口', 'Local port');
  String get localChangePortHint => _t(
    'WebUI 本地监听端口（1–65535），保存后实例地址同步更新',
    'Local WebUI port (1–65535); the instance address updates when saved',
  );
  String localPortInUse(int port) => _t(
    '端口 {port} 已被其他本地实例使用',
    'Port {port} is used by another local instance',
    {'port': port},
  );
  String localPortOccupied(int port) => _t(
    '端口 {port} 已被其他程序占用',
    'Port {port} is already in use by another program',
    {'port': port},
  );
  String get localChangePortConfirmTitle => _t('修改端口', 'Change port');
  String localChangePortRunningConfirm(String name) => _t(
    '实例“{name}”正在运行。修改端口需要先停止实例，修改完成后会自动重新启动，是否继续？',
    '"{name}" is running. Changing the port requires stopping the instance first and will restart it after the change. Continue?',
    {'name': name},
  );
  String get localChangePortConfirmStop => _t('停止并修改', 'Stop and change');
  String localChangePortUpdated(int port) =>
      _t('端口已修改为 {port}', 'Port changed to {port}', {'port': port});
  String localChangePortFailed(String detail) => _t(
    '修改端口失败：{detail}',
    'Failed to change port: {detail}',
    {'detail': detail},
  );
  String localChangePortRestartFailed(String detail) => _t(
    '端口已修改，但实例重新启动失败：{detail}',
    'Port changed, but restarting the instance failed: {detail}',
    {'detail': detail},
  );

  // Local instance login credential reset.
  String get localResetCredentialsAction =>
      _t('重置登录凭证', 'Reset login credentials');
  String get localResetCredentialsInputTitle =>
      _t('重置登录凭证', 'Reset login credentials');
  String get localResetCredentialsPasswordLabel => _t('新密码', 'New password');
  String get localResetCredentialsPasswordHint => _t(
    '至少 8 个字符，最多 1024 个 UTF-8 字节',
    'At least 8 characters, up to 1024 UTF-8 bytes',
  );
  String get localResetCredentialsRegenerate => _t('重新生成', 'Regenerate');
  String get localResetCredentialsSubmit => _t('确认', 'Confirm');
  String get localResetCredentialsPasswordEmpty =>
      _t('密码不能为空', 'Password must not be empty');
  String get localResetCredentialsPasswordTooShort =>
      _t('密码至少需要 8 个字符', 'Password must be at least 8 characters');
  String get localResetCredentialsPasswordTooLong =>
      _t('密码不能超过 1024 个 UTF-8 字节', 'Password must not exceed 1024 UTF-8 bytes');
  String get localResetCredentialsConfirmTitle =>
      _t('重置登录凭证', 'Reset login credentials');
  String localResetCredentialsRunningConfirm(String name) => _t(
    '实例“{name}”正在运行。重置登录凭证需要先停止实例，重置完成后会自动重新启动，是否继续？',
    '"{name}" is running. Resetting the login credentials requires stopping the instance first and will restart it after reset. Continue?',
    {'name': name},
  );
  String get localResetCredentialsConfirmStop => _t('停止并重置', 'Stop and reset');
  String localResetCredentialsFailed(String detail) => _t(
    '重置登录凭证失败：{detail}',
    'Failed to reset login credentials: {detail}',
    {'detail': detail},
  );
  String get localResetCredentialsDoneTitle =>
      _t('登录凭证已重置', 'Login credentials reset');
  String get localResetCredentialsDoneHint => _t(
    '以下为新密码，可在浏览器中手动登录 WebUI 时使用：',
    'Use the new password below to sign in to the WebUI manually in a browser:',
  );
  String localResetCredentialsRestartFailed(String detail) => _t(
    '登录凭证已重置，但实例重新启动失败：{detail}',
    'Login credentials were reset, but restarting the instance failed: {detail}',
    {'detail': detail},
  );
  String get localResetCredentialsCopied =>
      _t('已复制新密码到剪贴板', 'New password copied to clipboard');

  // File manager system open.
  String get fileManagerOpenInSystem =>
      _t('在系统文件管理器中打开', 'Open in system file manager');
  String fileManagerOpenSystemFailed(String detail) => _t(
    '无法在系统文件管理器中打开：{detail}',
    'Failed to open in system file manager: {detail}',
    {'detail': detail},
  );

  // Local instance management menu and open directory.
  String get localManageInstanceAction => _t('管理实例', 'Manage instance');
  String get localAutoStartEnableAction => _t('启用自动启动', 'Enable auto start');
  String get localAutoStartDisableAction => _t('关闭自动启动', 'Disable auto start');
  String localAutoStartUpdateFailed(String detail) => _t(
    '更新自动启动设置失败：{detail}',
    'Failed to update auto start setting: {detail}',
    {'detail': detail},
  );
  String get localOpenInstanceDirAction => _t('打开实例目录', 'Open instance folder');
  String localOpenInstanceDirMissing(String path) =>
      _t('实例目录不存在：{path}', 'Instance folder not found: {path}', {'path': path});
  String localOpenInstanceDirFailed(String detail) => _t(
    '无法打开实例目录：{detail}',
    'Failed to open instance folder: {detail}',
    {'detail': detail},
  );

  // Local deployment cancellation and start interruption.
  String get localDeployCancelling => _t('正在取消…', 'Cancelling…');
  String get localDeployCancelled => _t('已取消', 'Cancelled');
  String get localStopStartingConfirmTitle =>
      _t('中断启动实例？', 'Cancel starting instance?');
  String localStopStartingConfirmMessage(String name) => _t(
    '实例“{name}”正在准备或启动，停止将中断本次启动，是否继续？',
    'The instance "{name}" is preparing or starting. Stopping will interrupt this startup. Continue?',
    {'name': name},
  );
  String get localStopStartingConfirmAction => _t('停止', 'Stop');

  // Android single local instance switching.
  String get androidLocalSwitchTitle => _t('切换本地实例', 'Switch local instance');
  String androidLocalSwitchMessage(String current, String target) => _t(
    'Android 完整版同一时间只能运行一个本地实例。是否停止「{current}」并启动「{target}」？',
    'The Android full build can run only one local instance at a time. Stop "{current}" and start "{target}"?',
    {'current': current, 'target': target},
  );
  String get androidLocalSwitchConfirm => _t('停止并启动', 'Stop and start');
  String get androidLocalSwitchBusy => _t(
    '另一个本地实例正在启动或停止，请稍候再试',
    'Another local instance is starting or stopping. Please try again shortly.',
  );

  // Background keep-alive (Android full build).
  String get keepAliveMenuLabel => _t('后台保活', 'Background keep-alive');
  String get keepAliveTitle => _t('后台保活', 'Background keep-alive');
  String get keepAliveDescription => _t(
    '部分手机会在后台禁止联网或结束进程，导致本地实例离线。已开启的项目不会跳转；未开启的请点进去开启。',
    'Some phones block background networking or kill background processes, '
        'causing local instances to go offline. Enabled items are not opened; '
        'tap an item that is off to enable it in system settings.',
  );
  String get keepAliveBattery => _t('忽略电池优化', 'Ignore battery optimizations');
  String get keepAliveAutostart => _t('允许自启动', 'Allow auto-start');
  String get keepAliveBackground => _t('后台运行（无限制）', 'Background unrestricted');
  String get keepAliveOn => _t('已开启', 'Enabled');
  String get keepAliveOffHint =>
      _t('点击去系统设置开启', 'Tap to enable in system settings');
  String get keepAliveUndetectable => _t(
    '无法自动检测，点击去系统设置确认',
    'Cannot check automatically; tap to confirm in system settings',
  );
  String get keepAliveLockHint => _t(
    '请在最近任务中下拉锁定本应用。这项无法自动检测。',
    'Lock this app in the recent-tasks view. This cannot be checked automatically.',
  );
  String get keepAliveNotifications => _t('允许通知', 'Allow notifications');
  String get keepAliveNotificationsOffHint =>
      _t('点击请求通知权限', 'Tap to allow notifications');
  String get keepAliveDone => _t('完成', 'Done');
  String get keepAliveDontAsk => _t('不再提示', "Don't remind me again");

  // Easter egg.
  String easterEggTapsRemaining(int remaining) {
    final key = switch (remaining) {
      5 || 4 || 3 || 2 || 1 => '@egg.$remaining',
      _ => '@egg.other',
    };
    return _t(
      switch (remaining) {
        5 => '还差 5 次',
        4 => '开发者模式正在热身，还差 4 次',
        3 => '仑质在门后数数，还差 3 次',
        2 => '海内存知己，天涯若比邻。还差 2 次',
        1 => '剑阁峥嵘而崔嵬，还差 1 次',
        _ => '还差 {remaining} 次',
      },
      switch (remaining) {
        5 => '5 taps to go',
        4 => 'Developer mode is warming up — 4 taps to go',
        3 => 'lunzhiPenxil is counting behind the door — 3 taps to go',
        2 =>
          'If you have friends who know your heart, '
              'distance cannot keep you apart. 2 taps to go',
        1 => 'The Sword Pass, steep and sheer. 1 tap to go',
        _ => '{remaining} taps to go',
      },
      {'remaining': remaining},
      key,
    );
  }
}

String _russianPlural(int count, String one, String few, String many) {
  final n10 = count % 10;
  final n100 = count % 100;
  if (n10 == 1 && n100 != 11) return one;
  if (n10 >= 2 && n10 <= 4 && (n100 < 12 || n100 > 14)) return few;
  return many;
}

String _interpolate(String template, Map<String, Object?> params, String code) {
  final buffer = StringBuffer();
  var index = 0;
  while (index < template.length) {
    final char = template[index];
    if (char != '{') {
      buffer.write(char);
      index++;
      continue;
    }
    final end = _findClosingBrace(template, index);
    if (end < 0) {
      buffer.write(char);
      index++;
      continue;
    }
    final inner = template.substring(index + 1, end);
    buffer.write(_renderPlaceholder(inner, params, code));
    index = end + 1;
  }
  return buffer.toString();
}

String _renderPlaceholder(
  String inner,
  Map<String, Object?> params,
  String code,
) {
  final comma = _topLevelComma(inner);
  if (comma < 0) return _formatPlainPlaceholder(inner, params);
  final name = inner.substring(0, comma).trim();
  final rest = inner.substring(comma + 1).trimLeft();
  if (!rest.startsWith('plural')) return _formatPlainPlaceholder(name, params);
  final afterPlural = rest.substring('plural'.length).trimLeft();
  if (!afterPlural.startsWith(',')) {
    return _formatPlainPlaceholder(name, params);
  }
  final forms = _parsePluralForms(afterPlural.substring(1).trimLeft());
  final value = params[name];
  final count = value is num
      ? value.toInt()
      : int.tryParse('${value ?? 0}') ?? 0;
  final category = _pluralCategory(code, count);
  final body = forms[category] ?? forms['other'];
  if (body == null) return '';
  return _interpolate(body, params, code);
}

String _formatPlainPlaceholder(String name, Map<String, Object?> params) {
  final trimmed = name.trim();
  if (!params.containsKey(trimmed)) return '{$trimmed}';
  return '${params[trimmed]}';
}

Map<String, String> _parsePluralForms(String source) {
  final forms = <String, String>{};
  var index = 0;
  while (index < source.length) {
    while (index < source.length && _isWhitespace(source[index])) {
      index++;
    }
    if (index >= source.length) break;
    final selectorStart = index;
    while (index < source.length &&
        !_isWhitespace(source[index]) &&
        source[index] != '{') {
      index++;
    }
    final selector = source.substring(selectorStart, index);
    while (index < source.length && _isWhitespace(source[index])) {
      index++;
    }
    if (index >= source.length || source[index] != '{') break;
    final end = _findClosingBrace(source, index);
    if (end < 0) break;
    forms[selector] = source.substring(index + 1, end);
    index = end + 1;
  }
  return forms;
}

String _pluralCategory(String code, int count) {
  final value = count.abs();
  switch (code) {
    case 'ru':
      final n10 = value % 10;
      final n100 = value % 100;
      if (n10 == 1 && n100 != 11) return 'one';
      if (n10 >= 2 && n10 <= 4 && (n100 < 12 || n100 > 14)) return 'few';
      return 'many';
    case 'zh':
    case 'ja':
    case 'ko':
      return 'other';
    case 'fr':
      return value == 0 || value == 1 ? 'one' : 'other';
    default:
      return value == 1 ? 'one' : 'other';
  }
}

int _findClosingBrace(String source, int openIndex) {
  var depth = 0;
  for (var index = openIndex; index < source.length; index++) {
    final char = source[index];
    if (char == '{') {
      depth++;
    } else if (char == '}') {
      depth--;
      if (depth == 0) return index;
    }
  }
  return -1;
}

int _topLevelComma(String source) {
  var depth = 0;
  for (var index = 0; index < source.length; index++) {
    final char = source[index];
    if (char == '{') {
      depth++;
    } else if (char == '}') {
      depth--;
    } else if (char == ',' && depth == 0) {
      return index;
    }
  }
  return -1;
}

bool _isWhitespace(String char) =>
    char == ' ' || char == '\n' || char == '\r' || char == '\t';

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  static const _supportedLanguageCodes = <String>{
    'zh',
    'en',
    'ja',
    'ko',
    'de',
    'fr',
    'es',
    'it',
    'pt',
    'ru',
    'eo',
  };

  @override
  bool isSupported(Locale locale) =>
      _supportedLanguageCodes.contains(locale.languageCode);

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale));

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}
