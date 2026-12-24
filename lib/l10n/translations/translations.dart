import 'de.dart';
import 'eo.dart';
import 'es.dart';
import 'fr.dart';
import 'it.dart';
import 'ja.dart';
import 'ko.dart';
import 'pt.dart';
import 'ru.dart';

/// Translation tables keyed by the English template used in `_t(...)` calls.
const Map<String, Map<String, String>> appTranslations =
    <String, Map<String, String>>{
      'de': deStrings,
      'eo': eoStrings,
      'es': esStrings,
      'fr': frStrings,
      'it': itStrings,
      'ja': jaStrings,
      'ko': koStrings,
      'pt': ptStrings,
      'ru': ruStrings,
    };
