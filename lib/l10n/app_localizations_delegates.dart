import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart'
    show GlobalMaterialLocalizations, MaterialLocalizations;

import 'app_localizations.dart';

/// Wraps a Flutter localization delegate so locales without official
/// translations (currently Esperanto) fall back to English instead of
/// failing to load `MaterialLocalizations` and friends.
class _FallbackLocalizationsDelegate<T> extends LocalizationsDelegate<T> {
  const _FallbackLocalizationsDelegate(this._delegate);

  final LocalizationsDelegate<T> _delegate;

  static const _fallbackLocale = Locale('en');

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<T> load(Locale locale) =>
      _delegate.load(_delegate.isSupported(locale) ? locale : _fallbackLocale);

  @override
  bool shouldReload(_FallbackLocalizationsDelegate<T> old) => false;
}

/// Localization delegates used by the application root.
const List<LocalizationsDelegate<dynamic>> appLocalizationsDelegates =
    <LocalizationsDelegate<dynamic>>[
      _FallbackLocalizationsDelegate<MaterialLocalizations>(
        GlobalMaterialLocalizations.delegate,
      ),
      _FallbackLocalizationsDelegate<WidgetsLocalizations>(
        GlobalWidgetsLocalizations.delegate,
      ),
      _FallbackLocalizationsDelegate<CupertinoLocalizations>(
        GlobalCupertinoLocalizations.delegate,
      ),
      AppLocalizations.delegate,
    ];
