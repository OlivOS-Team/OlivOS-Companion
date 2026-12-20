import '../data/source_repository.dart';
import '../models/local_storage_settings.dart';

/// Returns the preferred tag for [channel] from the GitHub tag list (newest
/// first). Stable requires a formal tag without a `-` suffix; beta prefers a
/// pre-release tag but falls back to the newest tag when none exists.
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
  }
}
