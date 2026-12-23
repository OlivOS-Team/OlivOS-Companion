/// Reserved version identifier for the rolling `main` branch.
const String rollingVersionId = 'main';

/// Branch tracked by the rolling version.
const String rollingBranchName = 'main';

/// Prefix used for cached rolling snapshots keyed by commit SHA.
const String rollingSnapshotPrefix = 'main@';

/// Whether [tag] is the reserved rolling version identifier.
bool isRollingVersionTag(String tag) => tag.trim() == rollingVersionId;

/// Returns the first 7 characters of [sha], or the whole value if shorter.
String shortCommitSha(String? sha) {
  final trimmed = sha?.trim() ?? '';
  if (trimmed.isEmpty) return '';
  return trimmed.length <= 7 ? trimmed : trimmed.substring(0, 7);
}

/// Cache/metadata key for a rolling snapshot pinned to [commitSha].
String rollingSnapshotKey(String commitSha) =>
    '$rollingSnapshotPrefix${commitSha.trim()}';

/// Whether a version dropdown selection refers to a rolling version
/// (either the latest `main` or a pinned `main@<commit>`).
bool isRollingSelectionValue(String value) {
  final trimmed = value.trim();
  return trimmed == rollingVersionId ||
      trimmed.startsWith(rollingSnapshotPrefix);
}

/// Returns the commit SHA of a pinned `main@<commit>` selection, or null.
String? pinnedCommitFromSelection(String value) {
  final trimmed = value.trim();
  if (!trimmed.startsWith(rollingSnapshotPrefix)) return null;
  final commit = trimmed.substring(rollingSnapshotPrefix.length).trim();
  return commit.isEmpty ? null : commit;
}

/// Builds the dropdown selection value for a pinned rolling commit.
String rollingPinnedSelectionValue(String commitSha) =>
    rollingSnapshotKey(commitSha);
