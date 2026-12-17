import 'dart:math';

import 'homography.dart';

/// One drawing command of a `.sag` shape file.
class SagPrimitive {
  /// 0 = start (`G`), 1 = line (`G1`), 2 = clockwise arc, 3 = counter-
  /// clockwise arc.
  final int kind;
  final double x, y;

  /// Arc centre and radius (kinds 2 and 3 only).
  final double i, j, r;

  const SagPrimitive(
    this.kind,
    this.x,
    this.y, [
    this.i = 0,
    this.j = 0,
    this.r = 0,
  ]);
}

/// Reads the shop's `.sag` shape files (see [SagWriter]): the rectangle in
/// the header and the drawing commands. Used to check what the app writes
/// by reading it back, and to look at the shop's own files.
class SagReader {
  final double width, height;
  final List<SagPrimitive> primitives;

  const SagReader(this.width, this.height, this.primitives);

  static final _cmd = RegExp(
    r'^G([123])?X(-?[\d.]+)Y(-?[\d.]+)(?:I(-?[\d.]+)J(-?[\d.]+)R(-?[\d.]+))?$',
  );

  /// Biggest coordinate or radius accepted, in mm. The table cuts sheets of
  /// a few metres; a number past this (or `Infinity`, `NaN`, a radius of
  /// 1e300) only comes from a broken or hostile file, and an arc that big
  /// would make [contours] loop for ever and freeze the page.
  static const maxMm = 100000.0;

  /// Most points [contours] makes for one arc, whatever its size.
  static const maxArcSteps = 20000;

  static bool _sane(double v) => v.isFinite && v.abs() <= maxMm;

  /// Null when [text] is not a `.sag` the app understands.
  static SagReader? parse(String text) {
    final lines = text.split(RegExp(r'\r?\n'));
    if (lines.isEmpty) return null;
    final head = lines.first.trim().split(RegExp(r'\s+'));
    if (head.length != 2) return null;
    final w = double.tryParse(head[0]), h = double.tryParse(head[1]);
    if (w == null || h == null || !_sane(w) || !_sane(h)) return null;
    final prims = <SagPrimitive>[];
    var inGeometry = false;
    for (final raw in lines) {
      final l = raw.trim();
      if (l == ';GEOMETRYSECTION') inGeometry = true;
      if (l == ';ENDGEOMETRYSECTION') break;
      if (!inGeometry) continue;
      final m = _cmd.firstMatch(l);
      if (m == null) continue;
      final kind = m.group(1) == null ? 0 : int.parse(m.group(1)!);
      double? n(int g) => m.group(g) == null ? null : double.tryParse(m.group(g)!);
      final x = n(2), y = n(3);
      if (x == null || y == null || !_sane(x) || !_sane(y)) return null;
      if (kind >= 2) {
        final i = n(4), j = n(5), r = n(6);
        if (i == null || j == null || r == null) return null;
        if (!_sane(i) || !_sane(j) || !_sane(r) || r <= 0) return null;
        prims.add(SagPrimitive(kind, x, y, i, j, r));
      } else {
        prims.add(SagPrimitive(kind, x, y));
      }
    }
    return prims.isEmpty ? null : SagReader(w, h, prims);
  }

  /// Whether every arc starts and ends on its own circle: the distance from
  /// the centre (I, J) to the point before the arc and to its end point must
  /// be the radius R, within [tolMm]. The app writes 3 decimals, so its own
  /// arcs are off by a few thousandths at most; a file edited by hand or
  /// damaged could say one thing in I/J and another in R, and the table's
  /// software might follow the one this check did not draw.
  bool arcsConsistent({double tolMm = 0.1}) {
    Point2D? last;
    for (final p in primitives) {
      if (p.kind >= 2) {
        if (last == null) return false;
        final r0 = sqrt(pow(last.x - p.i, 2) + pow(last.y - p.j, 2));
        final r1 = sqrt(pow(p.x - p.i, 2) + pow(p.y - p.j, 2));
        if ((r0 - p.r).abs() > tolMm || (r1 - p.r).abs() > tolMm) {
          return false;
        }
      }
      last = Point2D(p.x, p.y);
    }
    return true;
  }

  /// The contours as points: lines as they are, arcs every [stepMm] (a
  /// full circle when an arc ends where it starts).
  List<List<Point2D>> contours({double stepMm = 0.5}) {
    final out = <List<Point2D>>[];
    List<Point2D>? cur;
    for (final p in primitives) {
      if (p.kind == 0) {
        cur = [Point2D(p.x, p.y)];
        out.add(cur);
        continue;
      }
      if (cur == null) continue;
      final from = cur.last;
      if (p.kind == 1) {
        cur.add(Point2D(p.x, p.y));
        continue;
      }
      final a0 = atan2(from.y - p.j, from.x - p.i);
      final a1 = atan2(p.y - p.j, p.x - p.i);
      var d = a1 - a0;
      final ccw = p.kind == 3;
      if (ccw) {
        while (d <= 1e-9) {
          d += 2 * pi;
        }
      } else {
        while (d >= -1e-9) {
          d -= 2 * pi;
        }
      }
      final steps = min(
        maxArcSteps,
        max(2, (d.abs() * p.r / stepMm).ceil()),
      );
      for (var s = 1; s <= steps; s++) {
        final a = a0 + d * s / steps;
        cur.add(Point2D(p.i + p.r * cos(a), p.j + p.r * sin(a)));
      }
    }
    return out;
  }
}
