import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'external_link.dart';
import 'license_document_page.dart';

/// Displays the bundled bilingual (English / Chinese) AGPL-3.0 license text.
class AgplLicensePage extends StatelessWidget {
  const AgplLicensePage({super.key, this.licenseText, this.openOriginal});

  /// Test seam; production loads the bundled bilingual license asset.
  final Future<String>? licenseText;

  /// Test seam; defaults to opening [englishLicenseUri] in the system browser.
  final Future<void> Function(Uri uri)? openOriginal;

  static final Uri englishLicenseUri = Uri.parse(
    'https://www.gnu.org/licenses/agpl-3.0.en.html',
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return LicenseDocumentPage(
      document: licenseText,
      pageKey: const Key('agpl-license-page'),
      title: l10n.agplLicenseTitle,
      assetPath: 'assets/licenses/agpl-3.0-zh-CN.txt',
      loadFailedText: l10n.agplLicenseLoadFailed,
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: IconButton(
            key: const Key('agpl-open-english'),
            tooltip: l10n.agplLicenseOpenEnglish,
            icon: const Icon(Icons.open_in_new),
            onPressed: () async {
              final open = openOriginal;
              if (open != null) {
                await open(englishLicenseUri);
              } else {
                await openExternalLink(context, englishLicenseUri);
              }
            },
          ),
        ),
      ],
    );
  }
}
