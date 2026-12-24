import 'dart:math';

import 'hole_detector.dart';
import 'homography.dart';
import 'mold_outline.dart';

/// Writes the shape file (.sag) the shop's WGglass / eCutter / Edit-Way
/// chain uses for pieces that are not plain rectangles (it sits in
/// `C:\trajetoria CNC\SHAPE`, named by the 8-character code typed in the
/// eCutter "Forma" field). A plain-text format, worked out from the shop's
/// own files:
///
/// * first line and `;X=`/`;Y=`: the order rectangle, in mm;
/// * `;GEOMETRYSECTION`: one primitive per line, each preceded by
///   `;LATTRIB=0` and `;ORIGINALGROUPID=-1`:
///   `G X Y` starts a contour, `G1 X Y` is a line, `G2`/`G3 X Y I J R` an
///   arc (clockwise / counter-clockwise, centre I,J, radius R);
/// * origin at the rectangle's corner, Y up — the same frame as the DXF.
///
/// The outline is written the way CAD draws it, not as thousands of tiny
/// lines (each joint is a kink for the table): straight edges are one line
/// and curves are arcs, within [lineToleranceMm] / [arcToleranceMm] of the
/// measured outline. It runs counter-clockwise, like the shop's own circle
/// (`G3`), and closes exactly on its first point. Lines end in CR LF.
class SagWriter {
  /// Largest distance a dropped point may be from a straight edge.
  static const lineToleranceMm = 0.03;

  /// Largest distance of the measured outline from a fitted arc.
  static const arcToleranceMm = 0.12;

  /// An arc spans at most this angle: wider ones fit a corner by accident.
  static const _maxSweep = 150 * pi / 180;

  /// Narrower than this, an "arc" is the wobble of a noisy edge: a line.
  static const _minSweep = 3 * pi / 180;

  /// Segments longer than this are straight edges, never part of an arc.
  static const _maxArcSegmentMm = 40.0;

  /// [points] use image orientation (Y down). The piece is moved to
  /// [padMm] from the rectangle's corner, as in the DXF. [rectWidth] and
  /// [rectHeight] are the order rectangle in whole mm.
  static String write(
    List<Point2D> points, {
    required int rectWidth,
    required int rectHeight,
    double padMm = 0,
    List<List<Point2D>> holes = const [],
  }) {
    if (points.length < 3) {
      throw ArgumentError(
        'Contorno precisa de pelo menos 3 pontos, recebeu ${points.length}',
      );
    }
    if (points.any((p) => !p.x.isFinite || !p.y.isFinite)) {
      throw ArgumentError('Contorno com coordenada inválida (NaN/infinito).');
    }
    // A hole with no points, NaN or a radius <= 0 would write "NaN" or a
    // zero circle into the file: refuse it like a broken outline.
    Hole.checkRings(holes);
    final ring = _prepare(points, padMm);
    final prims = _fit(ring);

    String f(double v) => v.toStringAsFixed(6);
    final out = StringBuffer();
    void line(String s) => out.write('$s\r\n');
    void primitive(String s) {
      line(';LATTRIB=0');
      line(';ORIGINALGROUPID=-1');
      line(s);
    }

    line('  ${rectWidth.toStringAsFixed(3)} ${rectHeight.toStringAsFixed(3)}');
    for (final h in _header(rectWidth, rectHeight)) {
      line(h);
    }
    line(';GEOMETRYSECTION');
    primitive('GX${f(ring.first.x)}Y${f(ring.first.y)}');
    for (final p in prims) {
      if (p.arc == null) {
        primitive('G1X${f(p.end.x)}Y${f(p.end.y)}');
      } else {
        final a = p.arc!;
        primitive(
          'G${a.ccw ? 3 : 2}X${f(p.end.x)}Y${f(p.end.y)}'
          'I${f(a.center.x)}J${f(a.center.y)}R${f(a.radius)}',
        );
      }
    }
    // Round holes marked on the mold: a start point on the right of each
    // and one full counter-clockwise circle (`G3` back to the start), the way
    // the shop's own files draw a hole.
    final minX = points.map((p) => p.x).reduce(min);
    final maxY = points.map((p) => p.y).reduce(max);
    for (final ring in holes) {
      final h = Hole.fromPolygon(ring);
      final cx = h.x - minX + padMm, cy = maxY - h.y + padMm;
      primitive('GX${f(cx + h.r)}Y${f(cy)}');
      primitive(
        'G3X${f(cx + h.r)}Y${f(cy)}I${f(cx)}J${f(cy)}R${f(h.r)}',
      );
    }
    line(';ENDGEOMETRYSECTION');
    line(';END');
    return out.toString();
  }

  /// What is wrong with [points] as a cutting outline (empty: nothing).
  /// Messages are for the person scanning the mold.
  static List<String> problems(List<Point2D> points) {
    if (points.length < 3) return ['O contorno tem menos de 3 pontos.'];
    if (points.any((p) => !p.x.isFinite || !p.y.isFinite)) {
      return ['O contorno tem uma coordenada inválida.'];
    }
    final out = <String>[];
    final xs = points.map((p) => p.x), ys = points.map((p) => p.y);
    final w = xs.reduce(max) - xs.reduce(min);
    final h = ys.reduce(max) - ys.reduce(min);
    if (w < 20 || h < 20) {
      out.add('O contorno é pequeno demais (menos de 2 cm): confira a foto.');
    }
    if (MoldOutline(points).wobble > 14) {
      out.add(
        'As bordas estão onduladas (a foto pegou sombra ou piso parecido com '
        'o molde). Confira o contorno na foto antes de cortar.',
      );
    }
    final ring = _thin(_dedupe(points), 0.2);
    if (ring.length >= 4 && _selfIntersects(ring)) {
      out.add(
        'O contorno se cruza sozinho: tem um laço ou uma dobra. Refaça a '
        'foto ou ajuste as bordas antes de enviar para a mesa.',
      );
    }
    return out;
  }

  /// The 8-character code to name the file with (like `00050AF0`, the ones
  /// the shop's own system uses): the eCutter keeps the shape's name in a
  /// short fixed field, so a longer name would be cut and the shape lost
  /// when the plan is saved. It is the time in seconds, in hexadecimal: it
  /// never repeats across phones and is far from the system's own codes.
  static String newCode([DateTime? now]) =>
      ((now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000)
          .toRadixString(16)
          .toUpperCase()
          .padLeft(8, '0');

  // ---- outline preparation ------------------------------------------------

  /// To the rectangle's frame (Y up, [padMm] from the corner), without
  /// repeated points, counter-clockwise, thinned to what the tolerance
  /// needs, starting at the lowest-left vertex.
  static List<Point2D> _prepare(List<Point2D> pts, double padMm) {
    final minX = pts.map((p) => p.x).reduce(min);
    final maxY = pts.map((p) => p.y).reduce(max);
    var ring = _dedupe([
      for (final p in pts) Point2D(p.x - minX + padMm, maxY - p.y + padMm),
    ]);
    if (_signedArea(ring) < 0) ring = ring.reversed.toList();
    ring = _thin(ring, lineToleranceMm);
    // Start at the lowest, then leftmost, vertex: always the same start.
    var s = 0;
    for (var i = 1; i < ring.length; i++) {
      final a = ring[i], b = ring[s];
      if (a.y < b.y - 1e-9 || ((a.y - b.y).abs() <= 1e-9 && a.x < b.x)) s = i;
    }
    return [...ring.sublist(s), ...ring.sublist(0, s)];
  }

  static List<Point2D> _dedupe(List<Point2D> p) {
    final out = <Point2D>[];
    for (final q in p) {
      if (out.isEmpty || _dist(out.last, q) > 0.01) out.add(q);
    }
    while (out.length > 1 && _dist(out.last, out.first) <= 0.01) {
      out.removeLast();
    }
    return out;
  }

  static double _signedArea(List<Point2D> p) {
    var a = 0.0;
    for (var i = 0; i < p.length; i++) {
      final q = p[(i + 1) % p.length];
      a += p[i].x * q.y - q.x * p[i].y;
    }
    return a / 2;
  }

  static double _dist(Point2D a, Point2D b) =>
      sqrt(pow(a.x - b.x, 2) + pow(a.y - b.y, 2));

  /// Douglas-Peucker on a closed ring: drops the points that lie within
  /// [tol] of the line between the points kept around them.
  static List<Point2D> _thin(List<Point2D> ring, double tol) {
    final n = ring.length;
    if (n <= 3) return ring;
    var far = 0;
    var best = 0.0;
    for (var i = 1; i < n; i++) {
      final d = _dist(ring[0], ring[i]);
      if (d > best) {
        best = d;
        far = i;
      }
    }
    final keep = List<bool>.filled(n, false)
      ..[0] = true
      ..[far] = true;
    void run(int a, int b) {
      // Open chain a..b (indices into the doubled ring), iteratively.
      final stack = <(int, int)>[(a, b)];
      while (stack.isNotEmpty) {
        final (lo, hi) = stack.removeLast();
        if (hi - lo < 2) continue;
        var idx = -1;
        var dmax = tol;
        final p = ring[lo % n], q = ring[hi % n];
        for (var k = lo + 1; k < hi; k++) {
          final d = _pointToSegment(ring[k % n], p, q);
          if (d > dmax) {
            dmax = d;
            idx = k;
          }
        }
        if (idx < 0) continue;
        keep[idx % n] = true;
        stack
          ..add((lo, idx))
          ..add((idx, hi));
      }
    }

    run(0, far);
    run(far, n);
    final kept = [
      for (var i = 0; i < n; i++)
        if (keep[i]) ring[i],
    ];
    // The two anchor points of the pass above may sit in the middle of a
    // straight edge: drop any point left on the line of its neighbors.
    var k = 0;
    while (k < kept.length && kept.length > 3) {
      final m = kept.length;
      final prev = kept[(k - 1 + m) % m], next = kept[(k + 1) % m];
      if (_pointToSegment(kept[k], prev, next) <= tol) {
        kept.removeAt(k);
        k = max(0, k - 1);
      } else {
        k++;
      }
    }
    return kept;
  }

  static double _pointToSegment(Point2D p, Point2D a, Point2D b) {
    final dx = b.x - a.x, dy = b.y - a.y;
    final l2 = dx * dx + dy * dy;
    if (l2 == 0) return _dist(p, a);
    final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / l2).clamp(0.0, 1.0);
    return _dist(p, Point2D(a.x + t * dx, a.y + t * dy));
  }

  // ---- lines and arcs ----------------------------------------------------

  /// Walks the ring once, taking the longest arc that fits the points ahead
  /// (4 or more, short segments, within tolerance) and a line otherwise.
  static List<_Prim> _fit(List<Point2D> ring) {
    final n = ring.length;
    final v = [...ring, ring.first]; // closed: v[n] == v[0]
    final prims = <_Prim>[];
    var i = 0;
    while (i < n) {
      var bestJ = -1;
      _Arc? bestArc;
      // Extend the arc while the points keep fitting one circle.
      for (var j = i + 3; j <= n; j++) {
        if (_dist(v[j - 1], v[j]) > _maxArcSegmentMm) break;
        if (_dist(v[i], v[i + 1]) > _maxArcSegmentMm) break;
        final arc = _fitArc(v.sublist(i, j + 1));
        if (arc == null) break;
        bestJ = j;
        bestArc = arc;
      }
      // A very short sweep is the wobble of a noisy edge, not a curve.
      if (bestArc != null && bestArc.sweep >= _minSweep) {
        prims.add(_Prim(v[bestJ], bestArc));
        i = bestJ;
      } else {
        prims.add(_Prim(v[i + 1], null));
        i++;
      }
    }
    return prims;
  }

  /// The arc through [p] (first to last point) if every point is within
  /// [arcToleranceMm] of one circle and it turns less than [_maxSweep];
  /// null otherwise. The centre is moved onto the chord's bisector so both
  /// ends are exactly [radius] from it (what the machine checks).
  static _Arc? _fitArc(List<Point2D> p) {
    final n = p.length;
    if (n < 4) return null;
    var mx = 0.0, my = 0.0;
    for (final q in p) {
      mx += q.x;
      my += q.y;
    }
    mx /= n;
    my /= n;
    var suu = 0.0, suv = 0.0, svv = 0.0;
    var suuu = 0.0, svvv = 0.0, suvv = 0.0, svuu = 0.0;
    for (final q in p) {
      final u = q.x - mx, w = q.y - my;
      suu += u * u;
      suv += u * w;
      svv += w * w;
      suuu += u * u * u;
      svvv += w * w * w;
      suvv += u * w * w;
      svuu += w * u * u;
    }
    final det = suu * svv - suv * suv;
    if (det.abs() < 1e-9 * max(1.0, suu * svv)) return null; // a straight run
    final b1 = 0.5 * (suuu + suvv), b2 = 0.5 * (svvv + svuu);
    var cx = (b1 * svv - b2 * suv) / det;
    var cy = (suu * b2 - suv * b1) / det;
    // Centre on the chord's bisector, nearest to the fitted centre.
    final a = p.first, b = p.last;
    final mxc = (a.x + b.x) / 2, myc = (a.y + b.y) / 2;
    final chord = _dist(a, b);
    if (chord < 1e-6) return null;
    final ux = (b.x - a.x) / chord, uy = (b.y - a.y) / chord;
    final t = (cx + mx - mxc) * ux + (cy + my - myc) * uy;
    cx = cx + mx - t * ux;
    cy = cy + my - t * uy;
    final r = _dist(Point2D(cx, cy), a);
    if (r < 1 || r > 50000) return null;
    final c = Point2D(cx, cy);
    for (final q in p) {
      if ((_dist(c, q) - r).abs() > arcToleranceMm) return null;
    }
    // Between two points the outline is the straight chord, not the circle:
    // the corners of a small regular polygon (an octagon of 30 mm sides) all
    // sit on one circle, but an arc through them would bulge ~3 mm out of
    // every side. The middle of each chord must be on the circle too.
    for (var k = 0; k + 1 < n; k++) {
      final m = Point2D((p[k].x + p[k + 1].x) / 2, (p[k].y + p[k + 1].y) / 2);
      if ((_dist(c, m) - r).abs() > arcToleranceMm) return null;
    }
    // Direction and sweep from the angles of consecutive points.
    var sweep = 0.0;
    final steps = <double>[];
    for (var k = 0; k + 1 < n; k++) {
      var d =
          atan2(p[k + 1].y - cy, p[k + 1].x - cx) -
          atan2(p[k].y - cy, p[k].x - cx);
      while (d > pi) {
        d -= 2 * pi;
      }
      while (d < -pi) {
        d += 2 * pi;
      }
      steps.add(d);
      sweep += d;
    }
    if (sweep.abs() < 1e-3 || sweep.abs() > _maxSweep) return null;
    // Every step must turn the same way (no zigzag across the arc).
    for (final d in steps) {
      if (d * sweep <= 0) return null;
    }
    return _Arc(c, r, sweep > 0, sweep.abs());
  }

  // ---- validity ------------------------------------------------------------

  static bool _selfIntersects(List<Point2D> r) {
    final n = r.length;
    bool ccw(Point2D a, Point2D b, Point2D c) =>
        (c.y - a.y) * (b.x - a.x) > (b.y - a.y) * (c.x - a.x);
    bool cross(Point2D a, Point2D b, Point2D c, Point2D d) =>
        ccw(a, c, d) != ccw(b, c, d) && ccw(a, b, c) != ccw(a, b, d);
    for (var i = 0; i < n; i++) {
      final a = r[i], b = r[(i + 1) % n];
      for (var j = i + 2; j < n; j++) {
        if (i == 0 && j == n - 1) continue; // adjacent through the wrap
        if (cross(a, b, r[j], r[(j + 1) % n])) return true;
      }
    }
    return false;
  }

  /// The part of the file that is the same in every sample the shop sent,
  /// except the rectangle.
  static List<String> _header(int w, int h) => [
    ';VER=5.0',
    ';DESC=',
    ';HEADERSECTION',
    ';X=${w.toStringAsFixed(6)}',
    ';Y=${h.toStringAsFixed(6)}',
    ';RX1=2.000000',
    ';RX2=2.000000',
    ';RY1=2.000000',
    ';RY2=2.000000',
    ';ORDERED=1',
    ';DISABLERIF=0',
    ';PRIMTOCUT=3244032',
    ';N=0',
    ';SX=0.000000',
    ';SY=0.000000',
    ';PERIM=0.000000',
    ';LENWORK=0.000000',
    ';LENROUNDEDWORK=0.000000',
    ';AREA=0.000000',
    ';UM=0',
    ';VERSO=0',
    ';LENBARS=0.000000',
    ';NUMBARS=0',
    ';TIPOIMPF=0',
    ';IMPFILE=',
    ';OPSORIGFILE=',
    ';NUMGENERICO=0',
    ';TIPOGENERICO=3',
    ';DESCTIPOGEN=STANDARD',
    ';FIXED=0',
    ';BPROPSHAPE=0',
    ';RFILMIN=0.000000',
    ';RFILALL=0.000000',
    ';DTRIM=0.000000',
    ';MTRIM=0',
    ';MX=0',
    ';MY=0',
    ';DTRIMING=0.000000',
    ';INSMODEING=3',
    ';QUOTAING=1',
    ';DPRIM=1',
    ';ETA=0',
    ';EFIL=1',
    ';EMIR=1',
    ';EINV=1',
    ';BLOCKGEOM=0',
    ';NOME=',
    '__000__;RX1=2.000000',
    '__000__;RX2=2.000000',
    '__000__;RY1=2.000000',
    '__000__;RY2=2.000000',
    ';ENDHEADERSECTION',
    ';MATERIALSECTION',
    ';MATERIALE=',
    ';TIPOMAT=0',
    ';SPESSORE=0.000000',
    ';COLORE=0',
    ';TIPOINC=0',
    ';LARGMAT=0.000000',
    ';SPESSBOCC=0.000000',
    ';ASPESSING=0.000000',
    ';ENDMATERIALSECTION',
    ';OPSPARAMSECTION',
    ';NUMPAR=0',
    ';ENDOPSPARAMSECTION',
    ';QUOTABOX',
    ';QUOTABOX[0]=9999.900000',
    ';QUOTABOX[1]=9999.900000',
    ';QUOTABOX[2]=-9999.900000',
    ';QUOTABOX[3]=-9999.900000',
    ';ENDQUOTABOX',
    ';COORDORIGREL',
    ':COORDORIGREL1=0.000000',
    ':COORDORIGREL2=0.000000',
    ';ENDCOORDORIGREL',
    ';QUOTESHAPE',
    ';ENDQUOTESHAPE',
    ';MACHINES',
    ';MACHINE="",-1,1,0,0,0,-1,0.000000',
    ';ENDMACHINES',
  ];
}

class _Arc {
  final Point2D center;
  final double radius;
  final bool ccw;
  final double sweep; // radians, positive
  const _Arc(this.center, this.radius, this.ccw, this.sweep);
}

class _Prim {
  final Point2D end;
  final _Arc? arc; // null: a line
  const _Prim(this.end, this.arc);
}
