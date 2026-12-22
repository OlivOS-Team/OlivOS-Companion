import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'license_document_page.dart';

/// Displays the bundled bilingual native and runtime third-party notices.
class ThirdPartyNoticesPage extends StatelessWidget {
  const ThirdPartyNoticesPage({super.key, this.notices});

  /// Test seam; production loads the bundled notices text asset.
  final Future<String>? notices;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return LicenseDocumentPage(
      document: notices,
      pageKey: const Key('third-party-notices-page'),
      title: l10n.thirdPartyNoticesTitle,
      assetPath: 'THIRD_PARTY_NOTICES.txt',
      loadFailedText: l10n.thirdPartyNoticesLoadFailed,
    );
  }
}
