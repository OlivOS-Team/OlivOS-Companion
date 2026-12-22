import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Scrollable page that renders a bundled license or notices document.
class LicenseDocumentPage extends StatefulWidget {
  const LicenseDocumentPage({
    super.key,
    required this.pageKey,
    required this.title,
    required this.assetPath,
    required this.loadFailedText,
    this.document,
    this.actions,
  });

  final Key pageKey;
  final String title;
  final String assetPath;
  final String Function(String detail) loadFailedText;

  /// Test seam; production loads [assetPath] from the asset bundle.
  final Future<String>? document;

  /// Optional actions shown on the right side of the app bar.
  final List<Widget>? actions;

  @override
  State<LicenseDocumentPage> createState() => _LicenseDocumentPageState();
}

class _LicenseDocumentPageState extends State<LicenseDocumentPage> {
  late final Future<String> _document = _loadDocument();

  Future<String> _loadDocument() async {
    final String text;
    final provided = widget.document;
    if (provided != null) {
      text = await provided;
    } else {
      final data = await rootBundle.load(widget.assetPath);
      text = utf8.decode(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    }
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: widget.pageKey,
      appBar: AppBar(title: Text(widget.title), actions: widget.actions),
      body: FutureBuilder<String>(
        future: _document,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  widget.loadFailedText('${snapshot.error}'),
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
