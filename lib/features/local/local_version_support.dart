import 'package:material_ui/material_ui.dart';

import '../../core/source_version.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_localizations.dart';

/// Formats the visible label for a stored local instance version.
String localVersionDisplayLabel(
  AppLocalizations l10n, {
  required String tag,
  String? commitSha,
}) {
  if (isRollingVersionTag(tag)) {
    final short = shortCommitSha(commitSha);
    return short.isEmpty
        ? rollingVersionId
        : l10n.localRollingVersionLabel(short);
  }
  return tag;
}

String rollingLatestItemLabel(AppLocalizations l10n, SourceBranchHead head) =>
    l10n.localRollingVersionLatest(head.shortSha);

String rollingPinnedItemLabel(AppLocalizations l10n, String commitSha) =>
    l10n.localRollingVersionPinned(shortCommitSha(commitSha));

Widget buildRollingErrorRow(
  BuildContext context, {
  required String detail,
  VoidCallback? onRetry,
}) {
  final theme = Theme.of(context);
  final l10n = AppLocalizations.of(context);
  return Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline, size: 16, color: theme.colorScheme.error),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            l10n.localRollingFetchFailed(detail),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
        if (onRetry != null)
          TextButton(onPressed: onRetry, child: Text(l10n.localRetry)),
      ],
    ),
  );
}

Widget buildRollingHint(BuildContext context, String text) {
  final theme = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(text, style: theme.textTheme.bodySmall),
  );
}
