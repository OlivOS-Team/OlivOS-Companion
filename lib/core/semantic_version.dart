/// Minimal semantic version parser/comparator used for app self-updates.
///
/// Supports an optional leading `v`, `major.minor[.patch]`, an optional
/// `-prerelease[.N]` suffix, and ignores `+build` metadata for ordering.
class SemanticVersion implements Comparable<SemanticVersion> {
  const SemanticVersion({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease = const <String>[],
  });

  final int major;
  final int minor;
  final int patch;
  final List<String> prerelease;

  bool get isPrerelease => prerelease.isNotEmpty;

  static SemanticVersion? tryParse(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('v') || value.startsWith('V')) {
      value = value.substring(1);
    }
    final plusIndex = value.indexOf('+');
    if (plusIndex >= 0) value = value.substring(0, plusIndex);
    if (value.isEmpty) return null;

    final dashIndex = value.indexOf('-');
    final String core;
    List<String> pre = const <String>[];
    if (dashIndex >= 0) {
      core = value.substring(0, dashIndex);
      final suffix = value.substring(dashIndex + 1);
      if (suffix.isEmpty) return null;
      pre = suffix.split('.');
      if (pre.any((part) => part.isEmpty)) return null;
    } else {
      core = value;
    }
    final parts = core.split('.');
    if (parts.isEmpty || parts.length > 3) return null;
    final numbers = <int>[];
    for (final part in parts) {
      if (!RegExp(r'^\d+$').hasMatch(part)) return null;
      final parsed = int.tryParse(part);
      if (parsed == null) return null;
      numbers.add(parsed);
    }
    while (numbers.length < 3) {
      numbers.add(0);
    }
    return SemanticVersion(
      major: numbers[0],
      minor: numbers[1],
      patch: numbers[2],
      prerelease: List.unmodifiable(pre),
    );
  }

  @override
  int compareTo(SemanticVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (prerelease.isEmpty && other.prerelease.isEmpty) return 0;
    if (prerelease.isEmpty) return 1;
    if (other.prerelease.isEmpty) return -1;
    final maxLength = prerelease.length > other.prerelease.length
        ? prerelease.length
        : other.prerelease.length;
    for (var i = 0; i < maxLength; i++) {
      if (i >= prerelease.length) return -1;
      if (i >= other.prerelease.length) return 1;
      final left = prerelease[i];
      final right = other.prerelease[i];
      final leftNumber = int.tryParse(left);
      final rightNumber = int.tryParse(right);
      if (leftNumber != null && rightNumber != null) {
        final comparison = leftNumber.compareTo(rightNumber);
        if (comparison != 0) return comparison;
        continue;
      }
      if (leftNumber != null) return -1;
      if (rightNumber != null) return 1;
      final comparison = left.compareTo(right);
      if (comparison != 0) return comparison;
    }
    return 0;
  }

  bool operator >(SemanticVersion other) => compareTo(other) > 0;
  bool operator <(SemanticVersion other) => compareTo(other) < 0;
  bool operator >=(SemanticVersion other) => compareTo(other) >= 0;
  bool operator <=(SemanticVersion other) => compareTo(other) <= 0;

  @override
  String toString() {
    final base = '$major.$minor.$patch';
    return prerelease.isEmpty ? base : '$base-${prerelease.join('.')}';
  }
}
