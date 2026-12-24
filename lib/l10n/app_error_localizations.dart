import '../data/auth_service.dart';
import '../data/config_transfer.dart';
import 'app_localizations.dart';

extension AppErrorLocalizations on AppLocalizations {
  String authFailureMessage(AuthFailure failure, {int? statusCode}) {
    return switch (failure) {
      AuthFailure.malformedResponse => message(
        '登录响应格式不正确',
        'The login response was invalid.',
      ),
      AuthFailure.invalidCredentials => message(
        '密码不正确或登录凭据已失效',
        'Incorrect password or expired login credentials.',
      ),
      AuthFailure.rateLimited => message(
        '尝试次数过多，请稍后再试',
        'Too many attempts. Please try again later.',
      ),
      AuthFailure.httpError => message(
        '登录失败（HTTP {status}）',
        'Login failed (HTTP {status}).',
        {'status': statusCode ?? '?'},
      ),
    };
  }

  String configTransferFailureMessage(
    ConfigTransferFailure failure, {
    String? detail,
  }) {
    final detailValue = detail ?? '';
    return switch (failure) {
      ConfigTransferFailure.invalidInstanceUrl => message(
        '配置中的实例地址无效',
        'The instance address in the configuration is invalid.',
      ),
      ConfigTransferFailure.malformedInstanceUrl => message(
        '实例地址无效：{detail}',
        'Invalid instance address: {detail}',
        {'detail': detailValue},
      ),
      ConfigTransferFailure.notCompanionConfig => message(
        '不是 OlivOS Companion 配置',
        'This is not an OlivOS Companion configuration.',
      ),
      ConfigTransferFailure.emptyContent => message(
        '配置内容为空',
        'The configuration is empty.',
      ),
      ConfigTransferFailure.corruptedContent => message(
        '配置内容损坏或编码不正确',
        'The configuration is damaged or incorrectly encoded.',
      ),
      ConfigTransferFailure.invalidFormat => message(
        '配置格式不正确',
        'The configuration format is invalid.',
      ),
      ConfigTransferFailure.unsupportedVersion => message(
        '配置版本不受支持',
        'The configuration version is not supported.',
      ),
      ConfigTransferFailure.noInstances => message(
        '配置中没有实例',
        'The configuration contains no instances.',
      ),
      ConfigTransferFailure.invalidInstanceFormat => message(
        '配置中的实例格式不正确',
        'An instance in the configuration has an invalid format.',
      ),
    };
  }
}
