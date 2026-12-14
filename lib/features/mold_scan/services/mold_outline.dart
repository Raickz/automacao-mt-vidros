import 'dart:math';

import 'homography.dart';
import 'polyline_simplifier.dart';

/// A closed outline in millimeters (the last point is NOT repeated). Every
/// operation returns a new outline; sizes and positions are exact, so a mold
/// resized to 1200 x 650 mm has a bounding box of exactly 1200 x 650 mm.
class MoldOutline {
  final List<Point2D> points;

  /// Round holes marked on the mold (each a ring of points), in the same
  /// frame as [points]: they go through the same turns, flips and scaling,
  /// so they stay where they were on the piece.
  final List<List<Point2D>> holes;

  const MoldOutline(this.points, {this.holes = const []});

  /// A new outline with these [pts], keeping the holes as they are (for the
  /// edge clean-ups, which do not move the piece).
  MoldOutline _h(List<Point2D> pts) => MoldOutline(pts, holes: holes);

  /// The same outline with these holes.
  MoldOutline withHoles(List<List<Point2D>> h) => MoldOutline(points, holes: h);

  List<List<Point2D>> _mapHoles(Point2D Function(Point2D) f) => [
    for (final h in holes) [for (final p in h) f(p)],
  ];

  double get minX => points.map((p) => p.x).reduce(min);
  double get maxX => points.map((p) => p.x).reduce(max);
  double get minY => points.map((p) => p.y).reduce(min);
  double get maxY => points.map((p) => p.y).reduce(max);
  double get width => maxX - minX;
  double get height => maxY - minY;

  /// Enclosed area in mm² (shoelace).
  double get areaMm2 {
    var a = 0.0;
    for (var i = 0; i < points.length; i++) {
      final p = points[i], q = points[(i + 1) % points.length];
      a += p.x * q.y - q.x * p.y;
    }
    return a.abs() / 2;
  }

  /// Length of the cut line in mm.
  double get perimeterMm {
    var s = 0.0;
    for (var i = 0; i < points.length; i++) {
      final p = points[i], q = points[(i + 1) % points.length];
      s += sqrt(pow(p.x - q.x, 2) + pow(p.y - q.y, 2));
    }
    return s;
  }

  /// Moved so the bounding box starts at (0, 0).
  MoldOutline normalized() {
    final x0 = minX, y0 = minY;
    Point2D f(Point2D p) => Point2D(p.x - x0, p.y - y0);
    return MoldOutline([for (final p in points) f(p)], holes: _mapHoles(f));
  }

  /// Stretched so the bounding box is exactly [w] x [h], starting at (0, 0).
  MoldOutline resized(double w, double h) {
    final x0 = minX, y0 = minY;
    final sx = width == 0 ? 1.0 : w / width,
        sy = height == 0 ? 1.0 : h / height;
    Point2D f(Point2D p) => Point2D((p.x - x0) * sx, (p.y - y0) * sy);
    return MoldOutline([for (final p in points) f(p)], holes: _mapHoles(f));
  }

  /// Multiplied by [fx] along x and [fy] along y, around the bounding box's
  /// top-left corner.
  MoldOutline scaled(double fx, double fy) => resized(width * fx, height * fy);

  /// Quarter turn clockwise (as seen on screen, where y points down).
  MoldOutline rotated90() {
    Point2D f(Point2D p) => Point2D(-p.y, p.x);
    return MoldOutline([
      for (final p in points) f(p),
    ], holes: _mapHoles(f)).normalized();
  }

  /// Pulls one side of the piece out by [mm]: everything beyond the middle
  /// of the piece (on that side) moves, the rest stays, so corners and curves
  /// keep their shape. [axisX]: the left/right sides; else the top/bottom.
  /// [far]: the right (or bottom) side; else the left (or top). A negative
  /// [mm] shortens the piece: a strip that wide, just past the middle, is
  /// taken out and the two parts joined, so the border never crosses itself.
  /// Holes follow the half they are in.
  MoldOutline stretched({
    required bool axisX,
    required bool far,
    required double mm,
  }) {
    if (points.isEmpty || mm == 0) return this;
    double v(Point2D p) => axisX ? p.x : p.y;
    Point2D at(Point2D p, double c) => axisX ? Point2D(c, p.y) : Point2D(p.x, c);
    final lo = points.map(v).reduce(min), hi = points.map(v).reduce(max);
    final mid = (lo + hi) / 2;
    final grow = mm > 0, s = mm.abs();
    // Where a coordinate goes. Growing: past the middle it moves out by s.
    // Shrinking: past the middle it moves in by s, but never past the middle
    // (the strip in between lands on the cut).
    bool moves(double c) => far ? c > mid : c < mid;
    double map(double c) {
      if (!moves(c)) return c;
      if (grow) return far ? c + s : c - s;
      return far ? max(mid, c - s) : min(mid, c + s);
    }

    // The breaks of [map]: the middle, and (shrinking) the far end of the
    // strip; an edge crossing one gets a point there, so each piece of it
    // moves in one piece.
    final breaks = [mid, if (!grow) far ? mid + s : mid - s];
    final out = <Point2D>[];
    void add(Point2D p) {
      if (out.isEmpty || (p.x - out.last.x).abs() + (p.y - out.last.y).abs() > 1e-9) {
        out.add(p);
      }
    }

    final n = points.length;
    for (var i = 0; i < n; i++) {
      final a = points[i], b = points[(i + 1) % n];
      add(at(a, map(v(a))));
      final va = v(a), vb = v(b);
      final ts = <double>[
        for (final c in breaks)
          if ((va - c) * (vb - c) < 0) (c - va) / (vb - va),
      ]..sort();
      for (final t in ts) {
        final q = Point2D(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
        final cq = v(q);
        if (grow && (cq - mid).abs() < 1e-9) {
          // the gap opened at the middle: both of its sides, in order
          final moved = at(q, far ? mid + s : mid - s);
          if (moves(va)) {
            add(moved);
            add(q);
          } else {
            add(q);
            add(moved);
          }
        } else {
          add(at(q, map(cq)));
        }
      }
    }
    while (out.length > 1 &&
        (out.first.x - out.last.x).abs() + (out.first.y - out.last.y).abs() <= 1e-9) {
      out.removeLast();
    }
    return MoldOutline(
      out,
      holes: [
        for (final h in holes)
          () {
            final c = h.map(v).reduce((a, b) => a + b) / h.length;
            final d = map(c) - c;
            return [
              for (final p in h) at(p, v(p) + d),
            ];
          }(),
      ],
    ).normalized();
  }

  /// Distance from (cx, cy) to the border of the outline, going in the
  /// direction (dx, dy) (e.g. -1, 0 = to the left); null when it never
  /// meets the border that way. This is how far a hole sits from an edge.
  double? edgeDistance(double cx, double cy, double dx, double dy) {
    final n = points.length;
    double? best;
    for (var i = 0; i < n; i++) {
      final a = points[i], b = points[(i + 1) % n];
      final ex = b.x - a.x, ey = b.y - a.y;
      final den = dx * ey - dy * ex;
      if (den.abs() < 1e-12) continue;
      final t = ((a.x - cx) * ey - (a.y - cy) * ex) / den;
      final u = ((a.x - cx) * dy - (a.y - cy) * dx) / den;
      if (t > 1e-9 && u >= 0 && u < 1 && (best == null || t < best)) best = t;
    }
    return best;
  }

  /// The outline with everything inside the rectangle cut away (a scrap
  /// stuck on the mold, a label): the border is closed with a straight line
  /// between where it enters and leaves the rectangle. Holes are left
  /// alone. Null when the rectangle touches nothing or too little is left.
  MoldOutline? erasedRect(double x0, double y0, double x1, double y1) {
    final n = points.length;
    if (n < 3 || x1 <= x0 || y1 <= y0) return null;
    bool inRect(Point2D p) => p.x > x0 && p.x < x1 && p.y > y0 && p.y < y1;
    final out = <Point2D>[];
    var touched = false;
    for (var i = 0; i < n; i++) {
      final a = points[i], b = points[(i + 1) % n];
      // Liang-Barsky: the part of a->b inside the rectangle, [t0, t1].
      var t0 = 0.0, t1 = 1.0;
      final dx = b.x - a.x, dy = b.y - a.y;
      var hit = true;
      for (final (pp, qq) in [
        (-dx, a.x - x0),
        (dx, x1 - a.x),
        (-dy, a.y - y0),
        (dy, y1 - a.y),
      ]) {
        if (pp == 0) {
          if (qq < 0) hit = false;
        } else {
          final t = qq / pp;
          if (pp < 0) {
            t0 = max(t0, t);
          } else {
            t1 = min(t1, t);
          }
        }
      }
      if (t0 >= t1) hit = false;
      if (!inRect(a)) out.add(a);
      if (hit) {
        touched = true;
        if (t0 > 0) out.add(Point2D(a.x + dx * t0, a.y + dy * t0));
        if (t1 < 1) out.add(Point2D(a.x + dx * t1, a.y + dy * t1));
      }
    }
    if (!touched || out.length < 3) return null;
    return MoldOutline(out, holes: holes).normalized();
  }

  MoldOutline flippedHorizontally() {
    Point2D f(Point2D p) => Point2D(-p.x, p.y);
    return MoldOutline([
      for (final p in points) f(p),
    ], holes: _mapHoles(f)).normalized();
  }

  MoldOutline flippedVertically() {
    Point2D f(Point2D p) => Point2D(p.x, -p.y);
    return MoldOutline([
      for (final p in points) f(p),
    ], holes: _mapHoles(f)).normalized();
  }

  /// Smooth closed curve through the points (Catmull-Rom), with a point at
  /// least every [maxStepMm]. Sampling is dense enough that straight
  /// segments between the points are indistinguishable from the curve.
  ///
  /// Corners (a turn over [cornerDegrees]) stay sharp and the sides next to
  /// them stay straight: a plain Catmull-Rom bulges every side of a polygon
  /// outwards (a 700 x 250 mm rectangle came out 875 x 312 mm, an L of
  /// 1000 x 600 came out 1192 x 715). The result keeps the bounding box of
  /// the points exactly, as every other edit does: the typed size is the
  /// size that is cut.
  MoldOutline splined({double maxStepMm = 3, double cornerDegrees = 30}) {
    final n = points.length;
    if (n < 3) return this;
    final cosMax = cos(cornerDegrees * pi / 180);
    bool isCorner(int i) {
      final a = points[(i - 1 + n) % n], b = points[i], c = points[(i + 1) % n];
      final ux = b.x - a.x, uy = b.y - a.y, vx = c.x - b.x, vy = c.y - b.y;
      final lu = sqrt(ux * ux + uy * uy), lv = sqrt(vx * vx + vy * vy);
      if (lu < 1e-9 || lv < 1e-9) return true;
      return (ux * vx + uy * vy) / (lu * lv) < cosMax;
    }

    final corner = [for (var i = 0; i < n; i++) isCorner(i)];
    final out = <Point2D>[];
    for (var i = 0; i < n; i++) {
      final p1 = points[i], p2 = points[(i + 1) % n];
      // At a corner the curve leaves along the side itself (no tangent
      // borrowed from the side before the corner).
      final p0 = corner[i] ? p1 : points[(i - 1 + n) % n];
      final p3 = corner[(i + 1) % n] ? p2 : points[(i + 2) % n];
      final len = sqrt(pow(p2.x - p1.x, 2) + pow(p2.y - p1.y, 2));
      final steps = max(1, (len / maxStepMm).ceil());
      for (var s = 0; s < steps; s++) {
        final t = s / steps, t2 = t * t, t3 = t2 * t;
        double c(double a, double b, double c0, double d) =>
            0.5 *
            (2 * b +
                (-a + c0) * t +
                (2 * a - 5 * b + 4 * c0 - d) * t2 +
                (-a + 3 * b - 3 * c0 + d) * t3);
        out.add(Point2D(c(p0.x, p1.x, p2.x, p3.x), c(p0.y, p1.y, p2.y, p3.y)));
      }
    }
    // What is left (a curve swinging a little past its points) is taken back
    // to the box of the points.
    final s = MoldOutline(out);
    if (s.width <= 0 || s.height <= 0) return _h(out);
    final x0 = minX, y0 = minY, sx = width / s.width, sy = height / s.height;
    final sx0 = s.minX, sy0 = s.minY;
    return _h([
      for (final p in out) Point2D(x0 + (p.x - sx0) * sx, y0 + (p.y - sy0) * sy),
    ]);
  }

  /// Fewer, straight segments within [toleranceMm] of the outline: the
  /// "maximum compatibility" mode for cutting software that dislikes
  /// thousands of tiny segments.
  MoldOutline simplified({double toleranceMm = 0.3}) {
    if (points.length < 4) return this;
    final open = PolylineSimplifier.simplify([
      ...points,
      points.first,
    ], toleranceMm);
    final closed = open.length > 1 ? open.sublist(0, open.length - 1) : open;
    return closed.length < 3 ? this : _h(closed);
  }

  /// Grows the outline by [mm] (negative shrinks it): every side moves out
  /// by exactly [mm], parallel to itself, and the corners are where the moved
  /// sides meet (a rectangle stays a rectangle, [mm] bigger on each side). A
  /// tip sharper than ~29° is cut flat instead of sticking out.
  /// Meant for the small margins used when cutting (a few millimeters); on
  /// tight concave corners a large margin can fold over.
  MoldOutline offset(double mm) {
    if (mm == 0 || points.length < 3) return this;
    // Repeated points have no direction: drop them.
    final pts = <Point2D>[];
    for (final p in points) {
      if (pts.isEmpty || (p.x - pts.last.x).abs() + (p.y - pts.last.y).abs() > 1e-9) {
        pts.add(p);
      }
    }
    while (pts.length > 1 &&
        (pts.first.x - pts.last.x).abs() + (pts.first.y - pts.last.y).abs() <= 1e-9) {
      pts.removeLast();
    }
    final n = pts.length;
    if (n < 3) return this;
    var area2 = 0.0;
    for (var i = 0; i < n; i++) {
      final p = pts[i], q = pts[(i + 1) % n];
      area2 += p.x * q.y - q.x * p.y;
    }
    // With y pointing down, a positive shoelace sum is clockwise on screen,
    // whose outward normal is (ty, -tx).
    final sign = area2 >= 0 ? 1.0 : -1.0;
    // Outward unit normal of each side i (pts[i] -> pts[i + 1]).
    final nx = List<double>.filled(n, 0), ny = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      final a = pts[i], b = pts[(i + 1) % n];
      final tx = b.x - a.x, ty = b.y - a.y;
      final len = sqrt(tx * tx + ty * ty);
      nx[i] = sign * ty / len;
      ny[i] = -sign * tx / len;
    }
    final out = <Point2D>[];
    for (var i = 0; i < n; i++) {
      final p = pts[i], j = (i - 1 + n) % n;
      final c = nx[j] * nx[i] + ny[j] * ny[i]; // cos of the turn
      // Miter: (n1 + n2) / (1 + cos) * mm, length mm / cos(turn / 2).
      // Above 4x mm (a turn over ~151°, a tip under ~29°) cut it flat.
      if (1 + c > 0.125) {
        final k = mm / (1 + c);
        out.add(Point2D(p.x + (nx[j] + nx[i]) * k, p.y + (ny[j] + ny[i]) * k));
      } else {
        out.add(Point2D(p.x + nx[j] * mm, p.y + ny[j] * mm));
        out.add(Point2D(p.x + nx[i] * mm, p.y + ny[i] * mm));
      }
    }
    return _h(out);
  }

  /// Chaikin corner cutting, [iterations] times: rounds off the stair steps
  /// of a traced photo contour without moving the overall size.
  MoldOutline smoothed({int iterations = 2}) {
    var pts = points;
    for (var it = 0; it < iterations; it++) {
      final n = pts.length;
      if (n < 3) break;
      final next = <Point2D>[];
      for (var i = 0; i < n; i++) {
        final p = pts[i], q = pts[(i + 1) % n];
        next.add(Point2D(0.75 * p.x + 0.25 * q.x, 0.75 * p.y + 0.25 * q.y));
        next.add(Point2D(0.25 * p.x + 0.75 * q.x, 0.25 * p.y + 0.75 * q.y));
      }
      pts = next;
    }
    return _h(pts);
  }

  /// Turned by [degrees] (clockwise on screen, y down) around its center.
  MoldOutline rotatedBy(double degrees) {
    final a = degrees * pi / 180, c = cos(a), sn = sin(a);
    final cx = (minX + maxX) / 2, cy = (minY + maxY) / 2;
    Point2D f(Point2D p) => Point2D(
      cx + (p.x - cx) * c - (p.y - cy) * sn,
      cy + (p.x - cx) * sn + (p.y - cy) * c,
    );
    return MoldOutline([for (final p in points) f(p)], holes: _mapHoles(f));
  }

  /// The small turn (within ±[maxDegrees]) that makes the bounding box
  /// smallest: a piece taped or photographed slightly crooked is measured
  /// square to its own edges instead of to the photo. Returns 0 when no
  /// turn shrinks the box by more than 0.3% (round and organic shapes).
  double straighteningAngle({double maxDegrees = 8}) {
    if (points.length < 3) return 0;
    double area(double deg) {
      final a = deg * pi / 180, c = cos(a), sn = sin(a);
      var x0 = double.infinity,
          x1 = -double.infinity,
          y0 = double.infinity,
          y1 = -double.infinity;
      for (final p in points) {
        final x = p.x * c - p.y * sn, y = p.x * sn + p.y * c;
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
      }
      return (x1 - x0) * (y1 - y0);
    }

    final base = area(0);
    var best = 0.0, bestArea = base;
    for (var d = -maxDegrees; d <= maxDegrees + 1e-9; d += 0.1) {
      final a = area(d);
      if (a < bestArea) {
        bestArea = a;
        best = d;
      }
    }
    return bestArea < base * 0.997 ? best : 0;
  }

  /// The exact circle (or ellipse) the points trace, when they trace one:
  /// null otherwise. Fitted by least squares on the principal axes, dropping
  /// the points that stick out (a shadow, a reflection) and refitting; kept
  /// only when EVERY point is within 3% of the radius of the result, which a
  /// rounded rectangle, a polygon or an organic outline never is. Axes within
  /// 1.2% of each other give a circle. The result is sampled every ~2 mm.
  ({MoldOutline outline, double a, double b})? _ellipseFit(
    List<Point2D> pts, {
    bool forceCircle = false,
  }) {
    final n = pts.length;
    if (n < 60) return null;
    var mx = 0.0, my = 0.0;
    for (final p in pts) {
      mx += p.x;
      my += p.y;
    }
    mx /= n;
    my /= n;
    var sxx = 0.0, sxy = 0.0, syy = 0.0;
    for (final p in pts) {
      sxx += (p.x - mx) * (p.x - mx);
      sxy += (p.x - mx) * (p.y - my);
      syy += (p.y - my) * (p.y - my);
    }
    final theta = 0.5 * atan2(2 * sxy, sxx - syy);
    final ct = cos(theta), st = sin(theta);
    // Principal frame: u along the long axis.
    final u = [for (final p in pts) (p.x - mx) * ct + (p.y - my) * st];
    final v = [for (final p in pts) -(p.x - mx) * st + (p.y - my) * ct];

    // A*u^2 + B*v^2 + C*u + D*v = 1 on the kept points (least squares).
    List<double>? solve(List<bool> keep) {
      final m = List.generate(4, (_) => List<double>.filled(5, 0));
      for (var i = 0; i < n; i++) {
        if (!keep[i]) continue;
        final row = [u[i] * u[i], v[i] * v[i], u[i], v[i]];
        for (var r = 0; r < 4; r++) {
          for (var c = 0; c < 4; c++) {
            m[r][c] += row[r] * row[c];
          }
          m[r][4] += row[r];
        }
      }
      for (var c = 0; c < 4; c++) {
        var piv = c;
        for (var r = c + 1; r < 4; r++) {
          if (m[r][c].abs() > m[piv][c].abs()) piv = r;
        }
        if (m[piv][c].abs() < 1e-18) return null;
        final tmp = m[c];
        m[c] = m[piv];
        m[piv] = tmp;
        for (var r = 0; r < 4; r++) {
          if (r == c) continue;
          final f = m[r][c] / m[c][c];
          for (var k = c; k < 5; k++) {
            m[r][k] -= f * m[c][k];
          }
        }
      }
      return [for (var r = 0; r < 4; r++) m[r][4] / m[r][r]];
    }

    // Centre, semi-axes from the coefficients (null when not an ellipse).
    ({double p, double q, double a, double b})? shape(List<double> k) {
      final aa = k[0], bb = k[1];
      if (aa <= 0 || bb <= 0) return null;
      final p = -k[2] / (2 * aa), q = -k[3] / (2 * bb);
      final kk = 1 + aa * p * p + bb * q * q;
      if (kk <= 0) return null;
      return (p: p, q: q, a: sqrt(kk / aa), b: sqrt(kk / bb));
    }

    double dev(({double p, double q, double a, double b}) e, int i) =>
        sqrt(pow((u[i] - e.p) / e.a, 2) + pow((v[i] - e.q) / e.b, 2)) - 1;

    var keep = List<bool>.filled(n, true);
    ({double p, double q, double a, double b})? e;
    for (var pass = 0; pass < 6; pass++) {
      final k = solve(keep);
      if (k == null) return null;
      e = shape(k);
      if (e == null) return null;
      final d = [for (var i = 0; i < n; i++) dev(e, i).abs()];
      final sorted = [...d]..sort();
      final med = sorted[n ~/ 2];
      final limit = max(0.004, 3 * med);
      keep = [for (var i = 0; i < n; i++) d[i] <= limit];
      if (keep.where((x) => x).length < 0.7 * n) return null;
    }
    final k = solve(keep);
    if (k == null) return null;
    e = shape(k);
    if (e == null) return null;
    for (var i = 0; i < n; i++) {
      if (dev(e, i).abs() > 0.03) return null;
    }
    if (_hasFlat(pts, [for (var i = 0; i < n; i++) _inwardMm(u[i], v[i], e)])) {
      return null;
    }
    final fitA = max(e.a, e.b), fitB = min(e.a, e.b);
    var a = e.a, b = e.b;
    if (forceCircle || (a - b).abs() / max(a, b) < 0.012) {
      a = b = (a + b) / 2;
    }
    if (a < 5 || b < 5) return null;
    final perimeter = pi * (3 * (a + b) - sqrt((3 * a + b) * (a + 3 * b)));
    final steps = max(180, min(4000, (perimeter / 2).ceil()));
    // Back from the principal frame.
    final outline = MoldOutline([
      for (var i = 0; i < steps; i++)
        () {
          final t = 2 * pi * i / steps;
          final uu = e!.p + a * cos(t), vv = e.q + b * sin(t);
          return Point2D(mx + uu * ct - vv * st, my + uu * st + vv * ct);
        }(),
    ]);
    return (outline: outline, a: fitA, b: fitB);
  }

  /// How far (mm) the point (u, v) of the principal frame lies inside the
  /// ellipse [e], along the ray from its centre (negative: outside).
  static double _inwardMm(
    double u,
    double v,
    ({double p, double q, double a, double b}) e,
  ) {
    final du = u - e.p, dv = v - e.q;
    final d = sqrt(du * du + dv * dv);
    final rho = sqrt(pow(du / e.a, 2) + pow(dv / e.b, 2));
    if (rho == 0) return 0;
    return d / rho - d; // ellipse radius along the ray minus the point's
  }

  /// Whether the outline has a straight cut across the round shape (a round
  /// table with one flat side): a run of at least 40 mm of consecutive
  /// points more than 1.5 mm inside the ellipse that lies on a straight line
  /// (within 1.2 mm). Rounding it off would cut the glass bigger than the
  /// mold there. A bump or a dent from the photo is short or not straight.
  static bool _hasFlat(List<Point2D> pts, List<double> inward) {
    final n = pts.length;
    // Start the scan at a point that is not inside a run.
    final start = [for (var i = 0; i < n; i++) i]
        .firstWhere((i) => inward[i] <= 1.5, orElse: () => -1);
    if (start < 0) return false;
    final run = <Point2D>[];
    bool straightRun() {
      if (run.length < 2) return false;
      final a = run.first, b = run.last;
      final len = sqrt(pow(b.x - a.x, 2) + pow(b.y - a.y, 2));
      if (len < 40) return false;
      for (final p in run) {
        final off =
            ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)).abs() / len;
        if (off > 1.2) return false;
      }
      return true;
    }

    for (var k = 1; k <= n; k++) {
      final i = (start + k) % n;
      if (inward[i] > 1.5) {
        run.add(pts[i]);
        continue;
      }
      if (straightRun()) return true;
      run.clear();
    }
    return false;
  }

  /// The semi-axes (long, short) of the ellipse this outline traces, or null
  /// when it is not one. A circle photographed with a slightly off scale on
  /// one diagonal shows up here as axes a few percent apart.
  ({double a, double b})? get ovalAxes {
    final f = _ellipseFit(resampled().points);
    return f == null ? null : (a: f.a, b: f.b);
  }

  /// How many times the outline bends one way and then the other at small
  /// angles (a few degrees per 6 mm): a wavy edge has many, a polygon, a
  /// circle or a smooth curve almost none. Corners (big turns) are not
  /// counted.
  int get wobble {
    final r = resampled(stepMm: 6).points;
    final n = r.length;
    if (n < 8) return 0;
    var flips = 0, last = 0;
    for (var i = 0; i < n; i++) {
      final a = r[(i - 1 + n) % n], b = r[i], c = r[(i + 1) % n];
      final v1x = b.x - a.x, v1y = b.y - a.y, v2x = c.x - b.x, v2y = c.y - b.y;
      final turn =
          atan2(v1x * v2y - v1y * v2x, v1x * v2x + v1y * v2y) * 180 / pi;
      if (turn.abs() < 1.5 || turn.abs() > 25) continue;
      final side = turn > 0 ? 1 : -1;
      if (last != 0 && side != last) flips++;
      last = side;
    }
    return flips;
  }

  /// Same outline with points every [stepMm] along its length.
  MoldOutline resampled({double stepMm = 1}) {
    final out = <Point2D>[];
    final n = points.length;
    var carry = 0.0;
    for (var i = 0; i < n; i++) {
      final a = points[i], b = points[(i + 1) % n];
      final len = sqrt(pow(b.x - a.x, 2) + pow(b.y - a.y, 2));
      if (len == 0) continue;
      var t = carry;
      while (t < len) {
        out.add(
          Point2D(a.x + (b.x - a.x) * t / len, a.y + (b.y - a.y) * t / len),
        );
        t += stepMm;
      }
      carry = t - len;
    }
    return out.length < 3 ? this : _h(out);
  }

  /// The editor's edge options, applied in this order, before the outline
  /// is brought to its final size. The starting size must be taken from this
  /// result, not from the raw outline: a traced edge zigzags by about a pixel
  /// and its bounding box is set by the outermost zigzags (and by any burr),
  /// so stretching the straightened outline back to the raw box made the
  /// whole piece 1-3 mm bigger.
  MoldOutline styled({
    bool regular = false,
    double straightToleranceMm = 5,
    bool smooth = false,
    bool simplify = false,
    bool circle = false,
  }) {
    var o = this;
    if (regular) {
      o = o.regularized(
        straightToleranceMm: straightToleranceMm,
        circle: circle,
      );
      // A rough photo (mottled floor, frayed edge) leaves the edges wavy at
      // the default tolerance. Widen it, up to 15 mm, only while the result
      // still wobbles: a clean outline is never touched.
      if (straightToleranceMm == 5 && o.wobble > _wobbleMax) {
        // The calmest candidate wins; on a tie, the one with fewer points.
        var best = o, bestScore = o.wobble * 100000 + o.points.length;
        for (final tol in const [10.0, 15.0]) {
          final w = regularized(straightToleranceMm: tol);
          final score = w.wobble * 100000 + w.points.length;
          if (score < bestScore) {
            best = w;
            bestScore = score;
          }
        }
        o = best;
      }
    }
    if (smooth) o = o.smoothed();
    if (simplify) o = o.simplified();
    return o;
  }

  /// Rebuilds the outline as glass is cut: straight edges and smooth
  /// curves, meeting at clean corners. A traced photo has small jogs and
  /// waves (a pixel step, a frayed cardboard edge) that the cutting table
  /// would faithfully copy.
  ///
  /// Corners are where the direction turns more than [cornerDegrees],
  /// measured over [spanMm] on each side (so a 1-2 mm jog is not a corner).
  /// Each stretch between corners becomes a straight line (a least-squares
  /// fit) when it stays within [straightToleranceMm] (scaled up
  /// on long edges: 0.3% of the length per mm of tolerance) of its chord, otherwise
  /// a curve smoothed over ~[smoothMm]. Corners between two straight edges
  /// are the exact intersection of the two fitted lines.
  MoldOutline regularized({
    double cornerDegrees = 35,
    double spanMm = 15,
    double straightToleranceMm = 5,
    double smoothMm = 12,
    bool circle = false,
  }) {
    final dense = resampled().points;
    final n = dense.length;
    final l = spanMm.round();
    if (n < 4 * l) return this;
    // A round or oval mold is an exact circle or ellipse in the glass: the
    // photo's bumps (a shadow, a reflection, a joint) must not be cut.
    final ideal = _ellipseFit(dense, forceCircle: circle);
    if (ideal != null) return ideal.outline.withHoles(holes);
    Point2D at(int i) => dense[((i % n) + n) % n];

    // Turning angle at every point, over +-l points.
    final turn = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      final a = at(i - l), b = at(i), c = at(i + l);
      final v1x = b.x - a.x, v1y = b.y - a.y, v2x = c.x - b.x, v2y = c.y - b.y;
      final d = sqrt(v1x * v1x + v1y * v1y) * sqrt(v2x * v2x + v2y * v2y);
      if (d == 0) continue;
      turn[i] = acos(((v1x * v2x + v1y * v2y) / d).clamp(-1.0, 1.0)) * 180 / pi;
    }
    final corners = <int>[];
    for (var i = 0; i < n; i++) {
      if (turn[i] < cornerDegrees) continue;
      var isMax = true;
      for (var k = -l; k <= l && isMax; k++) {
        final j = ((i + k) % n + n) % n;
        if (turn[j] > turn[i] || (turn[j] == turn[i] && j < i && k != 0)) {
          isMax = false;
        }
      }
      if (isMax) corners.add(i);
    }

    List<Point2D> smoothRun(List<Point2D> run, {required bool closed}) {
      final w = max(1, (smoothMm / 2).round());
      final m = run.length;
      final out = <Point2D>[];
      for (var i = 0; i < m; i++) {
        if (!closed && (i == 0 || i == m - 1)) {
          out.add(run[i]);
          continue;
        }
        // Shrink the window near the ends of an open run so its end
        // points stay put.
        final k = closed ? w : min(w, min(i, m - 1 - i));
        var sx = 0.0, sy = 0.0;
        for (var j = -k; j <= k; j++) {
          final p = run[((i + j) % m + m) % m];
          sx += p.x;
          sy += p.y;
        }
        out.add(Point2D(sx / (2 * k + 1), sy / (2 * k + 1)));
      }
      return out;
    }

    // Curves are fitted with cubic Béziers (as CAD draws them), loose
    // enough to ride over the photo's waves: one smooth curve per stretch,
    // split only where the shape really turns twice, and always joined
    // without a kink.
    final fitTol = max(2.0, straightToleranceMm * 0.5);

    if (corners.isEmpty) {
      // A closed curve (circle, oval, blob): four stretches whose joins
      // share their tangent.
      final sm = smoothRun(dense, closed: true);
      final m = sm.length;
      Point2D tangentAt(int i) => _unit(sm[(i + 3) % m], sm[(i - 3 + m) % m]);
      final out = <Point2D>[];
      for (var q = 0; q < 4; q++) {
        final from = q * m ~/ 4, to = (q + 1) * m ~/ 4;
        final run = [for (var i = from; i <= to; i++) sm[i % m]];
        final t1 = tangentAt(from), t2 = tangentAt(to % m);
        final curve = _sampleBeziers(
          _fitCubic(run, t1, Point2D(-t2.x, -t2.y), fitTol),
        );
        out.addAll(curve.sublist(0, curve.length - 1));
      }
      return _h(out);
    }

    // Runs between consecutive corners, and a straight-line fit for each.
    final runs = <List<Point2D>>[];
    for (var c = 0; c < corners.length; c++) {
      final from = corners[c];
      var to = corners[(c + 1) % corners.length];
      if (to <= from) to += n;
      runs.add([for (var i = from; i <= to; i++) at(i)]);
    }
    final lines = <(Point2D, Point2D)?>[]; // point on line, unit direction
    for (final run in runs) {
      final a = run.first, b = run.last;
      final len = sqrt(pow(b.x - a.x, 2) + pow(b.y - a.y, 2));
      var maxDev = 0.0;
      for (final p in run) {
        final dev = len == 0
            ? 0.0
            : ((b.x - a.x) * (a.y - p.y) - (a.x - p.x) * (b.y - a.y)).abs() /
                  len;
        maxDev = max(maxDev, dev);
      }
      if (len == 0 || maxDev > straightToleranceMm) {
        lines.add(null);
        continue;
      }
      // Total least squares on the middle of the run (its ends bend into
      // the neighboring corners).
      final cut = min(l ~/ 2, run.length ~/ 4);
      final mid = run.sublist(cut, run.length - cut);
      final mx = mid.map((p) => p.x).reduce((x, y) => x + y) / mid.length;
      final my = mid.map((p) => p.y).reduce((x, y) => x + y) / mid.length;
      var sxx = 0.0, sxy = 0.0, syy = 0.0;
      for (final p in mid) {
        sxx += (p.x - mx) * (p.x - mx);
        sxy += (p.x - mx) * (p.y - my);
        syy += (p.y - my) * (p.y - my);
      }
      final angle = 0.5 * atan2(2 * sxy, sxx - syy);
      lines.add((Point2D(mx, my), Point2D(cos(angle), sin(angle))));
    }

    // Two straight edges in a row that are nearly aligned are one edge
    // (a wave in it was taken for a corner): merge and refit.
    (Point2D, Point2D) fit(List<Point2D> pts) {
      final mx = pts.map((p) => p.x).reduce((x, y) => x + y) / pts.length;
      final my = pts.map((p) => p.y).reduce((x, y) => x + y) / pts.length;
      var sxx = 0.0, sxy = 0.0, syy = 0.0;
      for (final p in pts) {
        sxx += (p.x - mx) * (p.x - mx);
        sxy += (p.x - mx) * (p.y - my);
        syy += (p.y - my) * (p.y - my);
      }
      final angle = 0.5 * atan2(2 * sxy, sxx - syy);
      return (Point2D(mx, my), Point2D(cos(angle), sin(angle)));
    }

    var merged = true;
    while (merged && runs.length > 2) {
      merged = false;
      for (var c = 0; c < runs.length; c++) {
        final d = (c + 1) % runs.length;
        final a = lines[c], b = lines[d];
        if (a == null || b == null) continue;
        final cosAngle = (a.$2.x * b.$2.x + a.$2.y * b.$2.y).abs();
        if (cosAngle < cos(8 * pi / 180)) continue;
        final joined = [...runs[c], ...runs[d].skip(1)];
        runs[c] = joined;
        lines[c] = fit(joined);
        corners.removeAt(d);
        runs.removeAt(d);
        lines.removeAt(d);
        merged = true;
        break;
      }
    }

    // A short bump OUTWARD from a straight edge is not part of the glass: it
    // is a shadow, a floor joint or a stain that the photo's color test took
    // for the piece. It is absorbed by the straight edge, which is then
    // fitted on its two straight parts only. Only bumps made of a curve or
    // a ragged chain of short straight pieces (not a clean three-sided tab),
    // not taller than [_bumpMaxMm] and shorter than 3/4 of the shorter
    // neighbor. Dents (a hinge cut-out is one) and
    // anything with a long straight side stay: they may be real.
    double signedArea() {
      var s = 0.0;
      for (var i = 0; i < n; i++) {
        final a = dense[i], b = dense[(i + 1) % n];
        s += a.x * b.y - b.x * a.y;
      }
      return s;
    }

    final areaSign = signedArea() >= 0 ? 1.0 : -1.0;

    double distTo(Point2D p, (Point2D, Point2D) line) {
      final (o, d) = line;
      return ((p.x - o.x) * d.y - (p.y - o.y) * d.x).abs();
    }

    double chord(List<Point2D> r) =>
        sqrt(pow(r.last.x - r.first.x, 2) + pow(r.last.y - r.first.y, 2));

    var absorbed = true;
    while (absorbed && runs.length > 4) {
      absorbed = false;
      search:
      for (var p = 0; p < runs.length; p++) {
        if (lines[p] == null) continue;
        for (var g = 1; g <= 8; g++) {
          final q = (p + g + 1) % runs.length;
          if (q == p || g + 2 > runs.length) break;
          if (lines[q] == null) continue;
          final group = [for (var k = 1; k <= g; k++) (p + k) % runs.length];
          // Three straight sides are a clean tab or notch: real. A curve or a
          // longer chain of short pieces is a ragged shadow.
          if (g < 4 && group.every((k) => lines[k] != null)) continue;
          final straight = [...runs[p], ...runs[q].skip(1)];
          final line = fit(straight);
          final tight = max(8.0, 2 * straightToleranceMm);
          if (runs[p].any((pt) => distTo(pt, line) > tight) ||
              runs[q].any((pt) => distTo(pt, line) > tight)) {
            continue; // the two edges do not line up
          }
          // Direction of travel along the edge, to tell outward from inward.
          final dir = _unit(runs[q].last, runs[p].first);
          final (o, _) = line;
          var tallest = 0.0, inward = false;
          for (final k in group) {
            for (final pt in runs[k]) {
              final side = dir.x * (pt.y - o.y) - dir.y * (pt.x - o.x);
              if (side * areaSign > tight) inward = true;
              tallest = max(tallest, side.abs());
            }
          }
          if (inward || tallest > _bumpMaxMm) continue;
          final span = sqrt(
            pow(runs[group.last].last.x - runs[group.first].first.x, 2) +
                pow(runs[group.last].last.y - runs[group.first].first.y, 2),
          );
          if (span > 0.75 * min(chord(runs[p]), chord(runs[q]))) continue;
          runs[p] = straight;
          lines[p] = line;
          for (final i in ([...group, q]..sort()).reversed) {
            corners.removeAt(i);
            runs.removeAt(i);
            lines.removeAt(i);
          }
          absorbed = true;
          break search;
        }
      }
    }

    Point2D project(Point2D p, (Point2D, Point2D) line) {
      final (o, d) = line;
      final t = (p.x - o.x) * d.x + (p.y - o.y) * d.y;
      return Point2D(o.x + d.x * t, o.y + d.y * t);
    }

    // Corner c sits between run c-1 (ending there) and run c (starting there).
    final cornerPts = <Point2D>[];
    for (var c = 0; c < corners.length; c++) {
      final before = lines[(c - 1 + corners.length) % corners.length],
          after = lines[c];
      final raw = at(corners[c]);
      if (before != null && after != null) {
        final (o1, d1) = before;
        final (o2, d2) = after;
        final den = d1.x * d2.y - d1.y * d2.x;
        if (den.abs() > sin(10 * pi / 180)) {
          final t = ((o2.x - o1.x) * d2.y - (o2.y - o1.y) * d2.x) / den;
          cornerPts.add(Point2D(o1.x + d1.x * t, o1.y + d1.y * t));
          continue;
        }
      }
      cornerPts.add(
        before != null
            ? project(raw, before)
            : (after != null ? project(raw, after) : raw),
      );
    }

    final out = <Point2D>[];
    for (var c = 0; c < runs.length; c++) {
      out.add(cornerPts[c]);
      if (lines[c] != null) continue; // straight: next corner closes it
      final run = [...runs[c]];
      run[0] = cornerPts[c];
      run[run.length - 1] = cornerPts[(c + 1) % runs.length];
      final sm = smoothRun(run, closed: false);
      final k = min(5, sm.length - 1);
      final curve = _sampleBeziers(
        _fitCubic(
          sm,
          _unit(sm[k], sm[0]),
          _unit(sm[sm.length - 1 - k], sm.last),
          fitTol,
        ),
      );
      out.addAll(curve.sublist(1, curve.length - 1));
    }
    return out.length < 3 ? this : _h(out).squared();
  }

  /// Long edges that are within [toleranceDeg] of horizontal or vertical
  /// become exactly horizontal or vertical. A photo leaves a straight edge
  /// 0.3-0.7 degrees off (noise, perspective); the cutting table runs each
  /// such slope as a small kink, and the shape looks crooked. Every vertex
  /// joined by a horizontal edge gets the same Y, every one joined by a
  /// vertical edge the same X (their average). Curves (edges shorter than
  /// [minEdgeMm]) and really slanted edges are not touched, nor is an edge
  /// that climbs more than [maxRiseMm] end to end: that is a wall or niche
  /// out of square (1° over 1 m is 17 mm), which the mold is there to copy.
  /// Squaring it would move each end by half the climb, without warning.
  MoldOutline squared({
    double toleranceDeg = 2,
    double minEdgeMm = 40,
    double maxRiseMm = 12,
  }) {
    final p = points, n = p.length;
    if (n < 4) return this;
    final tol = tan(toleranceDeg * pi / 180);
    final yPar = List<int>.generate(n, (i) => i);
    final xPar = List<int>.generate(n, (i) => i);
    int find(List<int> par, int i) {
      while (par[i] != i) {
        par[i] = par[par[i]];
        i = par[i];
      }
      return i;
    }

    var any = false;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      final dx = p[j].x - p[i].x, dy = p[j].y - p[i].y;
      if (sqrt(dx * dx + dy * dy) < minEdgeMm) continue;
      if (dy.abs() <= dx.abs() * tol && dy.abs() <= maxRiseMm) {
        yPar[find(yPar, i)] = find(yPar, j); // horizontal: same Y
        any = true;
      } else if (dx.abs() <= dy.abs() * tol && dx.abs() <= maxRiseMm) {
        xPar[find(xPar, i)] = find(xPar, j); // vertical: same X
        any = true;
      }
    }
    if (!any) return this;
    final sumY = <int, double>{}, cntY = <int, int>{};
    final sumX = <int, double>{}, cntX = <int, int>{};
    for (var i = 0; i < n; i++) {
      final ry = find(yPar, i), rx = find(xPar, i);
      sumY[ry] = (sumY[ry] ?? 0) + p[i].y;
      cntY[ry] = (cntY[ry] ?? 0) + 1;
      sumX[rx] = (sumX[rx] ?? 0) + p[i].x;
      cntX[rx] = (cntX[rx] ?? 0) + 1;
    }
    return _h([
      for (var i = 0; i < n; i++)
        Point2D(
          sumX[find(xPar, i)]! / cntX[find(xPar, i)]!,
          sumY[find(yPar, i)]! / cntY[find(yPar, i)]!,
        ),
    ]);
  }
}

/// Wobble above which [MoldOutline.styled] widens the straight tolerance.
const _wobbleMax = 10;

/// Tallest bump (or dent) on a straight edge that [MoldOutline.regularized]
/// treats as a shadow or stain and straightens out, in mm.
const _bumpMaxMm = 80.0;

Point2D _unit(Point2D to, Point2D from) {
  final dx = to.x - from.x, dy = to.y - from.y;
  final l = sqrt(dx * dx + dy * dy);
  return l == 0 ? const Point2D(1, 0) : Point2D(dx / l, dy / l);
}

/// Points along the Béziers, about every 2 mm, ends included.
List<Point2D> _sampleBeziers(List<List<Point2D>> beziers) {
  final out = <Point2D>[];
  for (var b = 0; b < beziers.length; b++) {
    final c = beziers[b];
    var len = 0.0;
    for (var i = 0; i < 3; i++) {
      len += sqrt(pow(c[i + 1].x - c[i].x, 2) + pow(c[i + 1].y - c[i].y, 2));
    }
    final steps = max(4, (len / 2).ceil());
    for (var s = b == 0 ? 0 : 1; s <= steps; s++) {
      out.add(_bezierAt(c, s / steps));
    }
  }
  return out;
}

Point2D _bezierAt(List<Point2D> c, double t) {
  final u = 1 - t;
  final b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t;
  return Point2D(
    b0 * c[0].x + b1 * c[1].x + b2 * c[2].x + b3 * c[3].x,
    b0 * c[0].y + b1 * c[1].y + b2 * c[2].y + b3 * c[3].y,
  );
}

/// Least-squares cubic Bézier fitting with recursive splitting (Schneider,
/// "An algorithm for automatically fitting digitized curves", Graphics
/// Gems, 1990). [t1] is the unit tangent leaving the first point, [t2] the
/// one leaving the last point backwards. Max distance from the points to
/// the curve stays under [tol].
List<List<Point2D>> _fitCubic(
  List<Point2D> d,
  Point2D t1,
  Point2D t2,
  double tol, [
  int depth = 0,
]) {
  final n = d.length;
  double dist(Point2D a, Point2D b) =>
      sqrt(pow(a.x - b.x, 2) + pow(a.y - b.y, 2));
  if (n == 2) {
    final l = dist(d[0], d[1]) / 3;
    return [
      [
        d[0],
        Point2D(d[0].x + t1.x * l, d[0].y + t1.y * l),
        Point2D(d[1].x + t2.x * l, d[1].y + t2.y * l),
        d[1],
      ],
    ];
  }

  // Chord-length parameters.
  var u = List<double>.filled(n, 0);
  for (var i = 1; i < n; i++) {
    u[i] = u[i - 1] + dist(d[i], d[i - 1]);
  }
  final total = u[n - 1];
  if (total == 0) return [];
  u = [for (final v in u) v / total];

  List<Point2D> generate(List<double> u) {
    var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0;
    final p0 = d.first, p3 = d.last;
    for (var i = 0; i < n; i++) {
      final t = u[i], s = 1 - t;
      final b0 = s * s * s,
          b1 = 3 * s * s * t,
          b2 = 3 * s * t * t,
          b3 = t * t * t;
      final a1 = Point2D(t1.x * b1, t1.y * b1),
          a2 = Point2D(t2.x * b2, t2.y * b2);
      c00 += a1.x * a1.x + a1.y * a1.y;
      c01 += a1.x * a2.x + a1.y * a2.y;
      c11 += a2.x * a2.x + a2.y * a2.y;
      final tx = d[i].x - (p0.x * (b0 + b1) + p3.x * (b2 + b3));
      final ty = d[i].y - (p0.y * (b0 + b1) + p3.y * (b2 + b3));
      x0 += a1.x * tx + a1.y * ty;
      x1 += a2.x * tx + a2.y * ty;
    }
    final det = c00 * c11 - c01 * c01;
    var al = det.abs() < 1e-12 ? 0.0 : (x0 * c11 - x1 * c01) / det;
    var ar = det.abs() < 1e-12 ? 0.0 : (c00 * x1 - c01 * x0) / det;
    final seg = dist(p0, p3);
    if (al < seg * 1e-3 || ar < seg * 1e-3) al = ar = seg / 3;
    return [
      p0,
      Point2D(p0.x + t1.x * al, p0.y + t1.y * al),
      Point2D(p3.x + t2.x * ar, p3.y + t2.y * ar),
      p3,
    ];
  }

  (double, int) maxError(List<Point2D> c, List<double> u) {
    var worst = 0.0, at = n ~/ 2;
    for (var i = 1; i < n - 1; i++) {
      final e = dist(_bezierAt(c, u[i]), d[i]);
      if (e > worst) {
        worst = e;
        at = i;
      }
    }
    return (worst, at);
  }

  // Newton step: move each parameter to the closest point of the curve.
  List<double> reparam(List<Point2D> c, List<double> u) => [
    for (var i = 0; i < n; i++)
      () {
        final t = u[i], s = 1 - t;
        final q = _bezierAt(c, t);
        final q1 = Point2D(
          3 *
              (s * s * (c[1].x - c[0].x) +
                  2 * s * t * (c[2].x - c[1].x) +
                  t * t * (c[3].x - c[2].x)),
          3 *
              (s * s * (c[1].y - c[0].y) +
                  2 * s * t * (c[2].y - c[1].y) +
                  t * t * (c[3].y - c[2].y)),
        );
        final q2 = Point2D(
          6 *
              (s * (c[2].x - 2 * c[1].x + c[0].x) +
                  t * (c[3].x - 2 * c[2].x + c[1].x)),
          6 *
              (s * (c[2].y - 2 * c[1].y + c[0].y) +
                  t * (c[3].y - 2 * c[2].y + c[1].y)),
        );
        final num = (q.x - d[i].x) * q1.x + (q.y - d[i].y) * q1.y;
        final den =
            q1.x * q1.x +
            q1.y * q1.y +
            (q.x - d[i].x) * q2.x +
            (q.y - d[i].y) * q2.y;
        return den == 0 ? t : (t - num / den).clamp(0.0, 1.0);
      }(),
  ];

  var c = generate(u);
  var (err, split) = maxError(c, u);
  if (err < tol) return [c];
  if (err < tol * 4) {
    for (var it = 0; it < 6; it++) {
      u = reparam(c, u);
      c = generate(u);
      (err, split) = maxError(c, u);
      if (err < tol) return [c];
    }
  }
  if (depth > 12 || n < 6) return [c];
  split = split.clamp(2, n - 3);
  final center = _unit(d[split - 1], d[split + 1]);
  return [
    ..._fitCubic(d.sublist(0, split + 1), t1, center, tol, depth + 1),
    ..._fitCubic(
      d.sublist(split),
      Point2D(-center.x, -center.y),
      t2,
      tol,
      depth + 1,
    ),
  ];
}
