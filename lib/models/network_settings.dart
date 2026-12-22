/// How outbound HTTP requests choose a proxy.
enum ProxyMode { system, direct, manual }

enum ProxyStationType {
  prefix,
  template;

  static ProxyStationType parse(Object? value) {
    return value == ProxyStationType.template.name
        ? ProxyStationType.template
        : ProxyStationType.prefix;
  }
}

/// A GitHub download accelerator ("proxy station").
///
/// `prefix` prepends [url] to the original URL; `template` replaces
/// placeholders in [url] (`{url}`, `{owner}`, `{repo}`, `{tag}`).
class ProxyStation {
  const ProxyStation({
    required this.id,
    required this.name,
    required this.type,
    required this.url,
    this.appliesToHosts = defaultAppliesToHosts,
    this.priority = 100,
    this.enabled = true,
  });

  static const defaultAppliesToHosts = <String>[
    'github.com',
    'api.github.com',
    'codeload.github.com',
    'raw.githubusercontent.com',
    'objects.githubusercontent.com',
  ];

  final String id;
  final String name;
  final ProxyStationType type;
  final String url;
  final List<String> appliesToHosts;
  final int priority;
  final bool enabled;

  bool appliesTo(Uri target) => appliesToHosts.any(
    (host) => host.toLowerCase() == target.host.toLowerCase(),
  );

  /// Returns null if this station cannot rewrite [target] safely.
  Uri? buildUri(Uri target, {Map<String, String> variables = const {}}) {
    if (!enabled || !appliesTo(target)) return null;
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    final Uri parsed;
    try {
      parsed = Uri.parse(trimmed);
    } on FormatException {
      return null;
    }
    if (parsed.scheme != 'https') return null;

    switch (type) {
      case ProxyStationType.prefix:
        var base = trimmed;
        if (!base.endsWith('/')) base = '$base/';
        try {
          final result = Uri.parse('$base${target.toString()}');
          return result.scheme == 'https' ? result : null;
        } on FormatException {
          return null;
        }
      case ProxyStationType.template:
        var expanded = trimmed;
        expanded = expanded.replaceAll('{url}', target.toString());
        variables.forEach((key, value) {
          expanded = expanded.replaceAll('{$key}', value);
        });
        try {
          final result = Uri.parse(expanded);
          return result.scheme == 'https' ? result : null;
        } on FormatException {
          return null;
        }
    }
  }

  ProxyStation copyWith({
    String? id,
    String? name,
    ProxyStationType? type,
    String? url,
    List<String>? appliesToHosts,
    int? priority,
    bool? enabled,
  }) {
    return ProxyStation(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      url: url ?? this.url,
      appliesToHosts: appliesToHosts ?? this.appliesToHosts,
      priority: priority ?? this.priority,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'type': type.name,
      'url': url,
      'appliesToHosts': appliesToHosts,
      'priority': priority,
      'enabled': enabled,
    };
  }

  factory ProxyStation.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final url = json['url'];
    if (id is! String || name is! String || url is! String) {
      throw const FormatException('Invalid proxy station');
    }
    final rawHosts = json['appliesToHosts'];
    final rawPriority = json['priority'];
    return ProxyStation(
      id: id,
      name: name,
      type: ProxyStationType.parse(json['type']),
      url: url,
      appliesToHosts: rawHosts is List && rawHosts.every((e) => e is String)
          ? rawHosts.cast<String>().toList(growable: false)
          : defaultAppliesToHosts,
      priority: rawPriority is int ? rawPriority : 100,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
    );
  }
}

const builtinProxyStations = <ProxyStation>[
  ProxyStation(
    id: 'gh-proxy-com',
    name: 'GH-Proxy (gh-proxy.com)',
    type: ProxyStationType.prefix,
    url: 'https://gh-proxy.com/',
    priority: 10,
  ),
  ProxyStation(
    id: 'ghfast-top',
    name: 'GHFast (ghfast.top)',
    type: ProxyStationType.prefix,
    url: 'https://ghfast.top/',
    priority: 20,
  ),
  ProxyStation(
    id: 'gh-proxy-org',
    name: 'GH-Proxy (gh-proxy.org)',
    type: ProxyStationType.prefix,
    url: 'https://gh-proxy.org/',
    priority: 30,
  ),
  ProxyStation(
    id: 'fastgit-cc',
    name: 'FastGit (fastgit.cc)',
    type: ProxyStationType.prefix,
    url: 'https://fastgit.cc/',
    priority: 40,
  ),
  ProxyStation(
    id: 'hub-ddayh',
    name: 'Hub Ddayh (hub.ddayh.com)',
    type: ProxyStationType.prefix,
    url: 'https://hub.ddayh.com/',
    priority: 50,
  ),
  ProxyStation(
    id: 'gh-monlor',
    name: 'GH Monlor (gh.monlor.com)',
    type: ProxyStationType.prefix,
    url: 'https://gh.monlor.com/',
    priority: 60,
  ),
  ProxyStation(
    id: 'xsadwsd-kdns-fr',
    name: 'KDNS (xsadwsd.kdns.fr)',
    type: ProxyStationType.prefix,
    url: 'https://xsadwsd.kdns.fr/',
    priority: 70,
  ),
];

/// Built-in proxy stations that were removed after the plugin market list
/// changed; old saved settings are migrated away from them.
const _removedBuiltinProxyStationIds = <String>{
  'ghproxy-net',
  'githubproxy-cc',
};

/// A PyPI index mirror preset.
class PyPiMirror {
  const PyPiMirror({required this.id, required this.name, required this.url});

  final String id;
  final String name;
  final String url;
}

const pypiCustomId = 'custom';

const builtinPyPiMirrors = <PyPiMirror>[
  PyPiMirror(id: 'pypi', name: 'PyPI', url: ''),
  PyPiMirror(
    id: 'tuna',
    name: 'Tsinghua TUNA',
    url: 'https://pypi.tuna.tsinghua.edu.cn/simple',
  ),
  PyPiMirror(
    id: 'aliyun',
    name: 'Aliyun',
    url: 'https://mirrors.aliyun.com/pypi/simple/',
  ),
  PyPiMirror(
    id: 'tencent',
    name: 'Tencent Cloud',
    url: 'https://mirrors.cloud.tencent.com/pypi/simple',
  ),
  PyPiMirror(
    id: 'ustc',
    name: 'USTC',
    url: 'https://pypi.mirrors.ustc.edu.cn/simple/',
  ),
];

/// One resolved download route for a target URL.
class DownloadRoute {
  const DownloadRoute({
    required this.id,
    required this.name,
    required this.uri,
    this.stationId,
  });

  final String id;
  final String name;
  final Uri uri;
  final String? stationId;

  bool get isDirect => stationId == null;
}

/// User settings for outbound network access and source downloads.
class NetworkSettings {
  const NetworkSettings({
    this.proxyMode = ProxyMode.system,
    this.proxyUrl = '',
    this.proxyBypass = defaultProxyBypass,
    this.downloadSourceId = directSourceId,
    this.proxyStations = builtinProxyStations,
    this.autoFallback = true,
    this.pypiIndexUrl = '',
  });

  static const String directSourceId = 'direct';
  static const String defaultProxyBypass = 'localhost,127.0.0.1,::1';

  /// Global HTTP(S) proxy settings.
  final ProxyMode proxyMode;
  final String proxyUrl;
  final String proxyBypass;

  /// GitHub-related downloads (source archives and GitHub API).
  /// Selected download source: [directSourceId] or a [ProxyStation.id].
  final String downloadSourceId;
  final List<ProxyStation> proxyStations;
  final bool autoFallback;

  /// Python-related downloads: optional PyPI index mirror URL. Empty means
  /// the default PyPI index.
  final String pypiIndexUrl;

  /// Ordered candidate routes for [target].
  ///
  /// The selected source is tried first. When [autoFallback] is enabled the
  /// remaining enabled stations (by priority) and then direct are appended.
  List<DownloadRoute> downloadRoutes(
    Uri target, {
    Map<String, String> variables = const {},
  }) {
    final routes = <DownloadRoute>[];
    final seen = <String>{};

    void addDirect() {
      if (seen.add(directSourceId)) {
        routes.add(
          DownloadRoute(id: directSourceId, name: 'GitHub Direct', uri: target),
        );
      }
    }

    void addStation(ProxyStation station) {
      if (!seen.add(station.id)) return;
      final uri = station.buildUri(target, variables: variables);
      if (uri == null) return;
      routes.add(
        DownloadRoute(
          id: station.id,
          name: station.name,
          uri: uri,
          stationId: station.id,
        ),
      );
    }

    void addSelected() {
      if (downloadSourceId == directSourceId) {
        addDirect();
        return;
      }
      ProxyStation? selected;
      for (final station in proxyStations) {
        if (station.id == downloadSourceId) {
          selected = station;
          break;
        }
      }
      if (selected != null) {
        addStation(selected);
      }
    }

    addSelected();
    if (routes.isEmpty) addDirect();
    if (!autoFallback) return routes;

    final sorted = [...proxyStations]
      ..sort((a, b) => a.priority.compareTo(b.priority));
    for (final station in sorted) {
      if (station.enabled) addStation(station);
    }
    addDirect();
    return routes;
  }

  NetworkSettings copyWith({
    ProxyMode? proxyMode,
    String? proxyUrl,
    String? proxyBypass,
    String? downloadSourceId,
    List<ProxyStation>? proxyStations,
    bool? autoFallback,
    String? pypiIndexUrl,
  }) {
    return NetworkSettings(
      proxyMode: proxyMode ?? this.proxyMode,
      proxyUrl: proxyUrl ?? this.proxyUrl,
      proxyBypass: proxyBypass ?? this.proxyBypass,
      downloadSourceId: downloadSourceId ?? this.downloadSourceId,
      proxyStations: proxyStations ?? this.proxyStations,
      autoFallback: autoFallback ?? this.autoFallback,
      pypiIndexUrl: pypiIndexUrl ?? this.pypiIndexUrl,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'proxyMode': proxyMode.name,
      'proxyUrl': proxyUrl,
      'proxyBypass': proxyBypass,
      'downloadSourceId': downloadSourceId,
      'proxyStations': proxyStations.map((s) => s.toJson()).toList(),
      'autoFallback': autoFallback,
      'pypiIndexUrl': pypiIndexUrl,
    };
  }

  factory NetworkSettings.fromJson(Map<String, dynamic> json) {
    final rawMode = json['proxyMode'];
    final mode = switch (rawMode) {
      'direct' => ProxyMode.direct,
      'manual' => ProxyMode.manual,
      _ => ProxyMode.system,
    };
    var downloadSourceId = json['downloadSourceId'] is String
        ? json['downloadSourceId'] as String
        : directSourceId;
    final rawStations = json['proxyStations'];
    List<ProxyStation> stations = builtinProxyStations;
    if (rawStations is List) {
      final savedStations = <ProxyStation>[];
      for (final item in rawStations) {
        if (item is Map) {
          try {
            savedStations.add(
              ProxyStation.fromJson(Map<String, dynamic>.from(item)),
            );
          } on FormatException {
            // Skip malformed entries instead of discarding all settings.
          }
        }
      }
      final builtinById = <String, ProxyStation>{
        for (final station in builtinProxyStations) station.id: station,
      };
      final hasBuiltin = savedStations.any(
        (station) =>
            builtinById.containsKey(station.id) ||
            _removedBuiltinProxyStationIds.contains(station.id),
      );
      if (hasBuiltin) {
        // Keep the list aligned with the plugin market definitions while
        // preserving each built-in station's enabled flag and any custom
        // stations the user added.
        final resolved = <ProxyStation>[];
        final seen = <String>{};
        for (final saved in savedStations) {
          if (_removedBuiltinProxyStationIds.contains(saved.id)) continue;
          final builtin = builtinById[saved.id];
          if (builtin != null) {
            if (seen.add(saved.id)) {
              resolved.add(builtin.copyWith(enabled: saved.enabled));
            }
          } else if (seen.add(saved.id)) {
            resolved.add(saved);
          }
        }
        for (final builtin in builtinProxyStations) {
          if (seen.add(builtin.id)) resolved.add(builtin);
        }
        stations = resolved;
        if (_removedBuiltinProxyStationIds.contains(downloadSourceId)) {
          downloadSourceId = directSourceId;
        }
      } else {
        stations = savedStations;
      }
    }
    return NetworkSettings(
      proxyMode: mode,
      proxyUrl: json['proxyUrl'] is String ? json['proxyUrl'] as String : '',
      proxyBypass: json['proxyBypass'] is String
          ? json['proxyBypass'] as String
          : defaultProxyBypass,
      downloadSourceId: downloadSourceId,
      proxyStations: stations,
      autoFallback: json['autoFallback'] is bool
          ? json['autoFallback'] as bool
          : true,
      pypiIndexUrl: json['pypiIndexUrl'] is String
          ? json['pypiIndexUrl'] as String
          : '',
    );
  }
}
