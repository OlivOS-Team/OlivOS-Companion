import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// Displays the bundled native and runtime third-party notices.
class ThirdPartyNoticesPage extends StatefulWidget {
  const ThirdPartyNoticesPage({super.key, this.notices});

  /// Test seam; production loads the bundled notices text asset.
  final Future<String>? notices;

  @override
  State<ThirdPartyNoticesPage> createState() => _ThirdPartyNoticesPageState();
}

class _ThirdPartyNoticesPageState extends State<ThirdPartyNoticesPage> {
  late final Future<String> _notices =
      widget.notices ?? rootBundle.loadString('THIRD_PARTY_NOTICES.txt');

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      key: const Key('third-party-notices-page'),
      appBar: AppBar(title: Text(l10n.thirdPartyNoticesTitle)),
      body: FutureBuilder<String>(
        future: _notices,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n.thirdPartyNoticesLoadFailed('${snapshot.error}'),
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          final text = snapshot.data;
          if (text == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                children: [
                  SelectableText(
                    text,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
