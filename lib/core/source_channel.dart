import '../data/source_repository.dart';
import '../models/local_storage_settings.dart';
import 'source_version.dart';

/// Returns the preferred tag for [channel] from the GitHub tag list (newest
/// first). Stable requires a formal tag without a `-` suffix; beta prefers a
/// pre-release tag but falls back to the newest tag when none exists.
/// The rolling channel has no tag preference and returns null.
SourceTagInfo? preferredTagForChannel(
  List<SourceTagInfo> tags,
  SourceChannel channel,
) {
  if (tags.isEmpty) return null;
  switch (channel) {
    case SourceChannel.stable:
      for (final tag in tags) {
        if (!tag.isPrerelease) return tag;
      }
      return null;
    case SourceChannel.beta:
      for (final tag in tags) {
        if (tag.isPrerelease) return tag;
      }
      return tags.first;
    case SourceChannel.rolling:
      return null;
  }
}

/// Returns tags that belong to [channel], keeping the source order.
List<SourceTagInfo> filterTagsForChannel(
  List<SourceTagInfo> tags,
  SourceChannel channel,
) {
  switch (channel) {
    case SourceChannel.stable:
      return tags.where((tag) => !tag.isPrerelease).toList();
    case SourceChannel.beta:
      return tags.where((tag) => tag.isPrerelease).toList();
    case SourceChannel.rolling:
      return tags.toList();
  }
}

/// Preferred version selection value for [channel], without fallback.
String? preferredVersionForChannel(
  SourceVersionCatalog catalog,
  SourceChannel channel,
) {
  if (channel == SourceChannel.rolling) {
    return catalog.rolling != null ? rollingVersionId : null;
  }
  return preferredTagForChannel(catalog.tags, channel)?.name;
}

/// Preferred version selection value with the same fallback behaviour used by
/// the dialogs: when the channel has no matching version (or main failed to
/// load), fall back to the first available tag.
String? preferredVersionOrFallback(
  SourceVersionCatalog catalog,
  SourceChannel channel,
) {
  final preferred = preferredVersionForChannel(catalog, channel);
  if (preferred != null) return preferred;
  final fallbackChannel = channel == SourceChannel.rolling
      ? SourceChannel.stable
      : channel;
  return preferredTagForChannel(catalog.tags, fallbackChannel)?.name ??
      (catalog.tags.isNotEmpty ? catalog.tags.first.name : null);
}
