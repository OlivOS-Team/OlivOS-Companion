import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

/// OlivOS 脸谱：由任意文本确定性生成的头像。
///
/// 算法与 https://avatar.olivos.run 保持一致：
///   text -> 加盐 SHA-256 -> 18 位循环码 -> 6 个核心的条带状态
///        -> 44×44 几何与遮挡裁切 -> 品牌背景与圆角头像。

const String olivosFaceDomain = 'olivos-avatar-v1';
const String olivosFaceDefaultSalt = '599423';

/// 应用主页标题文本，同时也是应用 Logo 脸谱的现场生成输入。
const String olivosAppTitle = 'OlivOS';

/// 应用 logo 的输入文本：引用主页标题，修改标题会同步改变 logo。
const String olivosFaceLogoSeed = olivosAppTitle;

/// 实例头像的输入文本：实例名称 + NUL + WebUI 地址。
String olivosFaceSeedForInstance(String name, String baseUrl) =>
    '$name\u0000$baseUrl';

class OlivosFaceComponent {
  const OlivosFaceComponent(this.stripClass, this.core);

  final int stripClass;
  final int core;

  @override
  bool operator ==(Object other) =>
      other is OlivosFaceComponent &&
      other.stripClass == stripClass &&
      other.core == core;

  @override
  int get hashCode => Object.hash(stripClass, core);

  @override
  String toString() => 'OlivosFaceComponent($stripClass, $core)';
}

class OlivosFaceData {
  const OlivosFaceData({
    required this.input,
    required this.groups,
    required this.code,
    required this.components,
  });

  final String input;

  /// 核心 1→6 各自的 3 位循环码（格雷码）。
  final List<String> groups;

  /// 站点展示编码：#xxxxxx，每位 0~7。
  final String code;

  final List<OlivosFaceComponent> components;

  static OlivosFaceData fromText(
    String text, {
    String salt = olivosFaceDefaultSalt,
  }) {
    final preimage = '$olivosFaceDomain\u0000$salt\u0000$text';
    final digest = sha256.convert(utf8.encode(preimage)).bytes;
    final bits =
        ((digest[0] << 10) | (digest[1] << 2) | (digest[2] >> 6)) & 0x3ffff;
    final groups = <String>[
      for (var i = 0; i < 6; i++)
        ((bits >> (15 - i * 3)) & 7).toRadixString(2).padLeft(3, '0'),
    ];
    final digits = groups.map((g) => int.parse(g, radix: 2)).join();
    return OlivosFaceData(
      input: text,
      groups: List.unmodifiable(groups),
      code: '#$digits',
      components: List.unmodifiable(_decodeGroups(groups)),
    );
  }

  static List<OlivosFaceComponent> _decodeGroups(List<String> groups) {
    final components = <OlivosFaceComponent>[];
    for (var core = 1; core <= 6; core++) {
      final gray = int.parse(groups[core - 1], radix: 2);
      final raw = _grayDecode(gray);
      for (final cls in const [1, 2, 3]) {
        final bit = switch (cls) {
          1 => 4,
          2 => 2,
          _ => 1,
        };
        if ((raw & bit) != 0) {
          components.add(OlivosFaceComponent(cls, core));
        }
      }
    }
    return components;
  }

  static int _grayDecode(int gray) {
    var raw = 0;
    var bit = 0;
    for (var i = 2; i >= 0; i--) {
      bit ^= (gray >> i) & 1;
      raw |= bit << i;
    }
    return raw;
  }
}

/// 44×44 头像坐标系下的几何计算与遮挡裁切。
class OlivosFaceGeometry {
  OlivosFaceGeometry._();

  static const double space = 44.0;
  static const double _r = 14.344;
  static final double _t = _r * 0.2391;
  static final double _s = _r * 0.1897;
  static final double _l = _r * (1 + math.sqrt(3) * 0.2391 - 2 * 0.1897);
  static final double _gap = _r * 0.08947;
  static final double _along = _gap / 0.8660254;
  static const double _over = 6.5;
  static final double _lcut = _t / 0.8660254;
  static const double _cornerRadiusUnits = 0.36 * (space / 2); // 7.92
  static const List<double> _angles = [0, 60, 120, 180, 240, 300];
  static const Map<int, int> coreEdge = {1: 2, 2: 1, 3: 0, 4: 5, 5: 4, 6: 3};

  static final List<Offset> _vertices = [
    for (var k = 0; k < 6; k++)
      Offset(
        space / 2 + _r * math.cos(60 * k * math.pi / 180),
        space / 2 + _r * math.sin(60 * k * math.pi / 180),
      ),
  ];

  static final List<_EdgeData> _edges = [
    for (var i = 0; i < 6; i++) _buildEdge(i),
  ];

  static final List<List<Offset>> _ringPolygons = [
    for (var i = 0; i < 6; i++) _ringStrip(i),
  ];

  static final Map<String, Path> _pathCache = {};

  static _EdgeData _buildEdge(int i) {
    final a = _vertices[(i + 4) % 6];
    final b = _vertices[(i + 5) % 6];
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final length = math.sqrt(dx * dx + dy * dy);
    final u = Offset(dx / length, dy / length);
    final n = Offset(u.dy, -u.dx);
    return _EdgeData(
      u: u,
      n: n,
      mid: Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2),
      angle: _angles[i],
    );
  }

  /// 测试与调试用：六边形环第 [i] 条边对应的条带多边形。
  static List<Offset> ringPolygon(int i) => _ringPolygons[i];

  /// 测试与调试用：指定类别与核心的组件多边形。
  static List<Offset> componentPolygon(int stripClass, int core) =>
      _component(stripClass, core);

  static List<Offset> _stripPoly(
    Offset center,
    double angleDeg,
    double length,
    double thickness,
    bool wideUp,
  ) {
    final k = thickness / math.sqrt(3);
    final len = math.max(length, 2 * k + 0.5);
    var local = [
      Offset(-len / 2, thickness / 2),
      Offset(len / 2, thickness / 2),
      Offset(len / 2 - k, -thickness / 2),
      Offset(-len / 2 + k, -thickness / 2),
    ];
    if (wideUp) {
      local = [for (final p in local) Offset(p.dx, -p.dy)];
    }
    final a = angleDeg * math.pi / 180;
    final ca = math.cos(a);
    final sa = math.sin(a);
    return [
      for (final p in local)
        Offset(
          center.dx + p.dx * ca - p.dy * sa,
          center.dy + p.dx * sa + p.dy * ca,
        ),
    ];
  }

  static List<Offset> _edgeStrip(
    Offset mid,
    double angleDeg,
    double length,
    double thickness,
    Offset normal,
    bool baseOutward,
  ) {
    final a = angleDeg * math.pi / 180;
    final off = Offset(
      -math.sin(a) * thickness / 2,
      math.cos(a) * thickness / 2,
    );
    final dot = off.dx * normal.dx + off.dy * normal.dy;
    final wideUp = (dot > 0) != baseOutward;
    return _stripPoly(mid, angleDeg, length, thickness, wideUp);
  }

  static List<Offset> _ringStrip(int i) {
    final e = _edges[i];
    final center = e.mid + e.u * _s;
    return _edgeStrip(center, e.angle, _l, _t, e.n, false);
  }

  static double _borderDistance(Offset p, Offset d) {
    double? best;
    final candidates = [(0.0, 0), (space, 0), (0.0, 1), (space, 1)];
    for (final (value, axis) in candidates) {
      final dv = axis == 0 ? d.dx : d.dy;
      if (dv.abs() < 1e-9) continue;
      final pv = axis == 0 ? p.dx : p.dy;
      final t = (value - pv) / dv;
      if (t > 0 && (best == null || t < best)) best = t;
    }
    return best ?? 0;
  }

  static List<Offset> _extend(
    Offset start,
    Offset dir,
    Offset normal,
    double angle,
  ) {
    final d = _borderDistance(start, dir);
    final length = d + _over + 0.5;
    final center = start + dir * (length / 2);
    return _edgeStrip(center, angle, length, _t, normal, true);
  }

  static List<Offset> _forward(int core) {
    final e = _edges[coreEdge[core]!];
    final ax = _s + _l / 2 - _t / math.sqrt(3);
    final start = e.mid + e.u * ax;
    return _extend(start, e.u, e.n, e.angle);
  }

  static List<Offset> _reverse(int core) {
    final e = _edges[coreEdge[core]!];
    final ax = _s - _l / 2 + _t / math.sqrt(3) - _gap / 0.8660254;
    final start = e.mid + e.u * ax;
    return _extend(start, -e.u, e.n, e.angle);
  }

  static List<Offset> _turn(int core) {
    final eIdx = coreEdge[core]!;
    final e = _edges[eIdx];
    final ring = _ringPolygons[eIdx];
    final bc = ring[2];
    final p = bc + e.u * _along;
    final q = p + e.u * _lcut;
    final prev = _edges[(eIdx + 1) % 6];
    final ext = prev.u;
    final llong = _borderDistance(p, ext) + _over + 0.5;
    return [p, q, q + ext * llong, p + ext * llong];
  }

  static List<Offset> _component(int stripClass, int core) {
    return switch (stripClass) {
      1 => _forward(core),
      2 => _reverse(core),
      3 => _turn(core),
      _ => throw ArgumentError.value(stripClass, 'stripClass'),
    };
  }

  static List<Offset> _offsetConvex(List<Offset> poly, double dist) {
    final n = poly.length;
    var cx = 0.0;
    var cy = 0.0;
    for (final p in poly) {
      cx += p.dx;
      cy += p.dy;
    }
    cx /= n;
    cy /= n;
    final lines = <({Offset p, Offset d})>[];
    for (var i = 0; i < n; i++) {
      final a = poly[i];
      final b = poly[(i + 1) % n];
      var dx = b.dx - a.dx;
      var dy = b.dy - a.dy;
      final len = math.sqrt(dx * dx + dy * dy);
      dx /= len;
      dy /= len;
      var nx = dy;
      var ny = -dx;
      final mx = (a.dx + b.dx) / 2;
      final my = (a.dy + b.dy) / 2;
      if (nx * (mx - cx) + ny * (my - cy) < 0) {
        nx = -nx;
        ny = -ny;
      }
      lines.add((
        p: Offset(a.dx + nx * dist, a.dy + ny * dist),
        d: Offset(dx, dy),
      ));
    }
    final pts = <Offset>[];
    for (var i = 0; i < n; i++) {
      final l1 = lines[(i - 1 + n) % n];
      final l2 = lines[i];
      final den = l1.d.dx * l2.d.dy - l1.d.dy * l2.d.dx;
      if (den.abs() < 1e-9) {
        pts.add(l2.p);
        continue;
      }
      final t =
          ((l2.p.dx - l1.p.dx) * l2.d.dy - (l2.p.dy - l1.p.dy) * l2.d.dx) / den;
      pts.add(l1.p + l1.d * t);
    }
    return pts;
  }

  static Path _polyPath(List<Offset> poly) {
    final path = Path();
    if (poly.isEmpty) return path;
    path.moveTo(poly.first.dx, poly.first.dy);
    for (var i = 1; i < poly.length; i++) {
      path.lineTo(poly[i].dx, poly[i].dy);
    }
    path.close();
    return path;
  }

  static Path _unionAll(List<Path> paths) {
    Path? result;
    for (final path in paths) {
      result = result == null
          ? path
          : Path.combine(PathOperation.union, result, path);
    }
    return result ?? Path();
  }

  static Path? _classCover(
    List<({OlivosFaceComponent component, List<Offset> poly})> entries,
    int stripClass,
  ) {
    final paths = <Path>[
      for (final entry in entries)
        if (entry.component.stripClass == stripClass)
          _polyPath(_offsetConvex(entry.poly, _gap)),
    ];
    if (paths.isEmpty) return null;
    return _unionAll(paths);
  }

  static Path _buildWhitePath(List<OlivosFaceComponent> components) {
    final ringPaths = [for (final ring in _ringPolygons) _polyPath(ring)];
    final entries = [
      for (final c in components)
        (component: c, poly: _component(c.stripClass, c.core)),
    ];
    final cover1 = _classCover(entries, 1);
    final cover3 = _classCover(entries, 3);

    var white = _unionAll(ringPaths);
    for (final entry in entries) {
      var visible = _polyPath(entry.poly);
      final component = entry.component;
      if (component.stripClass == 2) {
        final blockers = <Path>[
          for (var core = 1; core <= 6; core++)
            if (core != component.core)
              _polyPath(_offsetConvex(_ringPolygons[coreEdge[core]!], _gap)),
        ];
        if (cover1 != null) blockers.add(cover1);
        if (cover3 != null) blockers.add(cover3);
        if (blockers.isNotEmpty) {
          visible = Path.combine(
            PathOperation.difference,
            visible,
            _unionAll(blockers),
          );
        }
      } else if (component.stripClass == 1 && cover3 != null) {
        visible = Path.combine(PathOperation.difference, visible, cover3);
      }
      white = Path.combine(PathOperation.union, white, visible);
    }
    return white;
  }

  /// 获取或计算文本对应的白色条带路径（已包含环与遮挡裁切）。
  static Path whitePathForSeed(String seed) {
    final cached = _pathCache[seed];
    if (cached != null) return cached;
    final data = OlivosFaceData.fromText(seed);
    final path = _buildWhitePath(data.components);
    if (_pathCache.length >= 128) {
      _pathCache.remove(_pathCache.keys.first);
    }
    _pathCache[seed] = path;
    return path;
  }

  static double get cornerRadiusUnits => _cornerRadiusUnits;
}

class _EdgeData {
  const _EdgeData({
    required this.u,
    required this.n,
    required this.mid,
    required this.angle,
  });

  final Offset u;
  final Offset n;
  final Offset mid;
  final double angle;
}

/// 44×44（可按尺寸缩放）的 OlivOS 脸谱头像。
class OlivosFaceAvatar extends StatelessWidget {
  const OlivosFaceAvatar({
    super.key,
    required this.seed,
    this.size = 44,
    this.backgroundGradient = true,
  });

  final String seed;
  final double size;

  /// 是否使用网站默认的背景渐变；关闭时使用纯品牌色 #00A0EA。
  final bool backgroundGradient;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          size: Size.square(size),
          painter: OlivosFacePainter(
            seed: seed,
            backgroundGradient: backgroundGradient,
          ),
        ),
      ),
    );
  }
}

class OlivosFacePainter extends CustomPainter {
  OlivosFacePainter({required this.seed, this.backgroundGradient = true})
    : _whitePath = OlivosFaceGeometry.whitePathForSeed(seed);

  final String seed;
  final bool backgroundGradient;
  final Path _whitePath;

  static const Color _brand = Color(0xFF00A0EA);
  static const Color _gradientTop = Color(0xFF00ACF6);
  static const Color _gradientBottom = Color(0xFF0078C4);

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final rect = Offset.zero & Size.square(side);
    final radius =
        OlivosFaceGeometry.cornerRadiusUnits *
        (side / OlivosFaceGeometry.space);
    final clip = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final scale = side / OlivosFaceGeometry.space;

    canvas.save();
    canvas.clipPath(clip);
    canvas.drawRect(
      rect,
      backgroundGradient
          ? (Paint()
              ..shader = ui.Gradient.linear(
                rect.topLeft,
                rect.bottomRight,
                const [_gradientTop, _gradientBottom],
              ))
          : (Paint()..color = _brand),
    );
    canvas.save();
    canvas.scale(scale);
    canvas.drawPath(
      _whitePath,
      Paint()
        ..color = Colors.white
        ..isAntiAlias = true,
    );
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant OlivosFacePainter oldDelegate) =>
      oldDelegate.seed != seed ||
      oldDelegate.backgroundGradient != backgroundGradient;
}
