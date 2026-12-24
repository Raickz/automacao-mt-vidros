import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'homography.dart';

/// A round hole marked on the mold (a tap, a sink): where, in mm, and how big.
class Hole {
  final double x;
  final double y;
  final double r;

  const Hole(this.x, this.y, this.r);

  double get diameter => 2 * r;

  /// The circle a ring of points stands for: its centre (average of the
  /// points) and mean radius. After a turn, a flip or an uneven stretch of
  /// the piece the ring is still round enough for this to be exact, and an
  /// uneven stretch gives the mean diameter: the hole stays a perfect circle.
  static Hole fromPolygon(List<Point2D> ring) {
    var cx = 0.0, cy = 0.0;
    for (final p in ring) {
      cx += p.x;
      cy += p.y;
    }
    cx /= ring.length;
    cy /= ring.length;
    var r = 0.0;
    for (final p in ring) {
      r += sqrt(pow(p.x - cx, 2) + pow(p.y - cy, 2));
    }
    return Hole(cx, cy, r / ring.length);
  }

  /// Throws [ArgumentError] when a ring of [rings] is not a usable hole:
  /// fewer than 3 points, a coordinate that is not finite, or no radius.
  static void checkRings(List<List<Point2D>> rings) {
    for (final ring in rings) {
      final ok =
          ring.length >= 3 &&
          ring.every((p) => p.x.isFinite && p.y.isFinite) &&
          Hole.fromPolygon(ring).r > 0;
      if (!ok) {
        throw ArgumentError('Furo com posição ou diâmetro inválido.');
      }
    }
  }

  /// The circle as a polygon of [n] points, to travel through the same
  /// transforms as the outline (rotation, scale, flips).
  List<Point2D> polygon([int n = 48]) => [
    for (var i = 0; i < n; i++)
      Point2D(x + r * cos(2 * pi * i / n), y + r * sin(2 * pi * i / n)),
  ];
}

/// Finds the holes drawn on a mold: the rings of black marker (one line or
/// two, as the shop draws them) on its wood or cardboard. Works on the flat
/// top-down photo and the outline already measured, in mm.
///
/// A mark counts as a hole only if it is a whole, round ring: dark pixels
/// forming one connected piece whose pixels all lie at about the same
/// distance from a centre, all around it, with nothing dark inside, and the
/// whole circle on the mold. Handwriting (pencil, lighter), numbers, tire
/// marks, shadows and the mold's edge are not rings and are ignored.
class HoleDetector {
  /// Smallest and largest hole diameters taken, in mm.
  static const minDiameterMm = 8.0;
  static const maxDiameterMm = 500.0;

  static List<Hole> detect({
    required img.Image image,
    required List<Point2D> contourMm,
    double pixelsPerMm = 1.0,
    List<String>? notes,
  }) {
    if (contourMm.length < 3) return const [];
    final ppm = pixelsPerMm;
    // Bounding box of the mold, in pixels of the flat photo.
    var x0 = double.infinity, y0 = double.infinity;
    var x1 = -double.infinity, y1 = -double.infinity;
    for (final p in contourMm) {
      x0 = min(x0, p.x * ppm);
      x1 = max(x1, p.x * ppm);
      y0 = min(y0, p.y * ppm);
      y1 = max(y1, p.y * ppm);
    }
    final bx = max(0, x0.floor()), by = max(0, y0.floor());
    final bw = min(image.width, x1.ceil() + 1) - bx;
    final bh = min(image.height, y1.ceil() + 1) - by;
    if (bw < 20 || bh < 20) return const [];

    final inside = _fillPolygon(contourMm, ppm, bx, by, bw, bh);
    // The wood's own brightness: the median of the pixels inside.
    final sample = <int>[];
    final lum = Uint8List(bw * bh);
    final chroma = Uint8List(bw * bh);
    final red = Uint8List(bw * bh); // red marker, the shop's usual pen
    for (var y = 0; y < bh; y++) {
      for (var x = 0; x < bw; x++) {
        final px = image.getPixel(bx + x, by + y);
        final r = px.r.toInt(), g = px.g.toInt(), b = px.b.toInt();
        final i = y * bw + x;
        lum[i] = ((299 * r + 587 * g + 114 * b) ~/ 1000);
        chroma[i] = max(r, max(g, b)) - min(r, min(g, b));
        if (r > 110 && r - g > 55 && r - b > 45 && r > 1.6 * g) red[i] = 1;
        if (inside[i] != 0 && (x + y * 3) % 7 == 0) sample.add(lum[i]);
      }
    }
    if (sample.length < 200) return const [];
    sample.sort();
    final wood = sample[sample.length ~/ 2];
    if (wood < 60) return const []; // too dark a mold to see marker on
    final limit = wood * 0.40;

    // Ink: black marker, or red marker (the shop's usual pen).
    final ink = Uint8List(bw * bh);
    final core = Uint8List(bw * bh);
    final coreLimit = wood * 0.30;
    for (var y = 0; y < bh; y++) {
      for (var x = 0; x < bw; x++) {
        final i = y * bw + x;
        if (inside[i] == 0) continue;
        final blackInk = lum[i] < limit && chroma[i] < 80;
        if (blackInk || red[i] != 0) ink[i] = 1;
        if (lum[i] < coreLimit && chroma[i] < 80) core[i] = 1;
      }
    }

    final holes = <Hole>[];
    final rings = <(double, double, double)>[];
    final seen = Uint8List(bw * bh);
    for (var start = 0; start < ink.length; start++) {
      if (ink[start] == 0 || seen[start] != 0) continue;
      final comp = _component(ink, seen, bw, bh, start);
      if (comp == null) continue;
      final ring = _asRing(comp, bw, inside, bh, ppm);
      if (ring != null) rings.add(ring);
    }

    // A drilled hole: a dark, round, solid blob.
    final seenCore = Uint8List(bw * bh);
    final blobs = <(double, double, double)>[];
    for (var start = 0; start < core.length; start++) {
      if (core[start] == 0 || seenCore[start] != 0) continue;
      final comp = _component(core, seenCore, bw, bh, start);
      if (comp == null) continue;
      final blob = _asBlob(comp, bw, ppm);
      if (blob != null) blobs.add(blob);
    }

    // A ring around a drilled hole stands for that hole (the true centre and
    // size); a ring alone is the hole itself.
    final usedBlobs = <int>{};
    for (final ring in rings) {
      var hit = -1;
      for (var k = 0; k < blobs.length; k++) {
        final dx = blobs[k].$1 - ring.$1, dy = blobs[k].$2 - ring.$2;
        if (sqrt(dx * dx + dy * dy) < 0.5 * ring.$3 && blobs[k].$3 < ring.$3) {
          hit = k;
          break;
        }
      }
      if (hit >= 0) {
        usedBlobs.add(hit);
        holes.add(_toMm(blobs[hit], bx, by, ppm));
      } else {
        holes.add(_toMm(ring, bx, by, ppm));
      }
    }
    for (var k = 0; k < blobs.length; k++) {
      if (!usedBlobs.contains(k)) holes.add(_toMm(blobs[k], bx, by, ppm));
    }
    // A tiny pilot hole inside a thin ring: the ring is only a mark, the
    // drill size is written beside it (not read), so use the usual one.
    final pilots = _pilotHoles(lum, inside, bw, bh, wood, ppm, bx, by);
    var added = 0;
    for (final p in pilots) {
      final near = holes.any(
        (h) => sqrt(pow(h.x - p.x, 2) + pow(h.y - p.y, 2)) < max(h.r, p.r) + 4,
      );
      if (!near) {
        holes.add(p);
        added++;
      }
    }
    if (added > 0) {
      notes?.add(
        '$added furo${added > 1 ? 's' : ''} com marca fina e só um ponto no meio: '
        'usei Ø ${pilotDiameterMm.round()} mm. Confira o número escrito ao lado '
        'e corrija o Ø no editor se for outro.',
      );
    }
    final merged = mergeConcentric(holes, notes: notes);
    merged.sort((a, b) => a.x != b.x ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
    return merged;
  }

  /// Drill size assumed for a pilot dot inside a thin ring (mm).
  static const pilotDiameterMm = 10.0;

  /// Small dark dots (a pilot hole) with a thin, darker ring around them
  /// (a pen circle, even faint). Hole = the dot's centre, Ø [pilotDiameterMm].
  static List<Hole> _pilotHoles(
    Uint8List lum,
    Uint8List inside,
    int w,
    int h,
    int wood,
    double ppm,
    int bx,
    int by,
  ) {
    final out = <Hole>[];
    final dotLimit = wood * 0.50;
    final seen = Uint8List(w * h);
    final maxDot = (minDiameterMm * ppm).ceil() + 6; // bigger = a real blob
    for (var start = 0; start < lum.length; start++) {
      if (seen[start] != 0 || inside[start] == 0 || lum[start] >= dotLimit) continue;
      // flood the dark pixels
      final comp = <int>[];
      final q = Queue<int>()..add(start);
      seen[start] = 1;
      var tooBig = false;
      while (q.isNotEmpty) {
        final i = q.removeFirst();
        comp.add(i);
        if (comp.length > 600) {
          tooBig = true;
          break;
        }
        final x = i % w, y = i ~/ w;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final nx = x + dx, ny = y + dy;
            if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
            final j = ny * w + nx;
            if (seen[j] == 0 && inside[j] != 0 && lum[j] < dotLimit) {
              seen[j] = 1;
              q.add(j);
            }
          }
        }
      }
      if (tooBig || comp.length < 6) continue;
      var minx = w, maxx = 0, miny = h, maxy = 0;
      var sx = 0.0, sy = 0.0;
      for (final i in comp) {
        final x = i % w, y = i ~/ w;
        minx = min(minx, x);
        maxx = max(maxx, x);
        miny = min(miny, y);
        maxy = max(maxy, y);
        sx += x + 0.5;
        sy += y + 0.5;
      }
      final dw = maxx - minx + 1, dh = maxy - miny + 1;
      if (dw > maxDot || dh > maxDot) continue;
      final asp = dw / dh;
      if (asp < 0.5 || asp > 2.0) continue;
      final cx = sx / comp.length, cy = sy / comp.length;
      if (!_hasThinRing(lum, inside, w, h, wood, cx, cy, ppm)) continue;
      out.add(Hole((bx + cx) / ppm, (by + cy) / ppm, pilotDiameterMm / 2));
    }
    return out;
  }

  /// True when a thin dark circle (6..40 mm wide) surrounds (cx, cy): almost
  /// every direction has a darker pixel at the same radius, and not at the
  /// radii just inside and outside it.
  static bool _hasThinRing(
    Uint8List lum,
    Uint8List inside,
    int w,
    int h,
    int wood,
    double cx,
    double cy,
    double ppm,
  ) {
    const n = 36;
    final lo = max(5, (3 * ppm).round()), hi = max(lo + 2, (20 * ppm).round());
    final limit = wood * 0.80;
    double score(int r) {
      var hit = 0, seenIn = 0;
      for (var k = 0; k < n; k++) {
        final a = 2 * pi * k / n;
        var dark = false, on = false;
        for (var d = -1; d <= 1; d++) {
          final px = (cx + (r + d) * cos(a)).floor();
          final py = (cy + (r + d) * sin(a)).floor();
          if (px < 0 || py < 0 || px >= w || py >= h || inside[py * w + px] == 0) continue;
          on = true;
          if (lum[py * w + px] < limit) dark = true;
        }
        if (on) seenIn++;
        if (dark) hit++;
      }
      return seenIn < n * 0.9 ? 0 : hit / n;
    }

    for (var r = lo; r <= hi; r++) {
      if (score(r) < 0.6) continue;
      // a thin line, not a shadow or a stain
      if (score(r - 5) > 0.45 || score(r + 5) > 0.45) continue;
      // clean inside: a slash or letter in there is writing (e.g. the Ø sign)
      var dark = 0, total = 0;
      for (var y = -r + 3; y <= r - 3; y++) {
        for (var x = -r + 3; x <= r - 3; x++) {
          final d = sqrt((x * x + y * y).toDouble());
          if (d < 10 || d > r - 3) continue;
          final px = (cx + x).floor(), py = (cy + y).floor();
          if (px < 0 || py < 0 || px >= w || py >= h) continue;
          total++;
          if (lum[py * w + px] < limit) dark++;
        }
      }
      if (total > 0 && dark > 0.30 * total) continue;
      return true;
    }
    return false;
  }

  /// One hole for each ring drawn with two lines (two circles around the
  /// same centre): otherwise both would be cut. The inner one is kept, since
  /// a hole can still be widened on the glass but never closed; [notes] gets
  /// both diameters so the worker can check the drawing.
  static List<Hole> mergeConcentric(List<Hole> holes, {List<String>? notes}) {
    final bySize = [...holes]..sort((a, b) => a.r.compareTo(b.r));
    final kept = <Hole>[];
    for (final h in bySize) {
      final inner = kept.where((k) {
        final d = sqrt(pow(h.x - k.x, 2) + pow(h.y - k.y, 2));
        return d + k.r <= h.r + 1 && d < max(3.0, 0.25 * k.r);
      }).firstOrNull;
      if (inner == null) {
        kept.add(h);
        continue;
      }
      String mm(double v) => v.toStringAsFixed(1).replaceAll('.', ',');
      notes?.add(
        'Um furo foi desenhado com duas linhas (Ø ${mm(inner.diameter)} e Ø ${mm(h.diameter)} mm): '
        'foi usado o círculo de dentro, Ø ${mm(inner.diameter)} mm. Confira no molde qual é a medida certa.',
      );
    }
    return kept;
  }

  static Hole _toMm((double, double, double) c, int bx, int by, double ppm) =>
      Hole((bx + c.$1) / ppm, (by + c.$2) / ppm, c.$3 / ppm);

  /// (cx, cy, r) in the box's pixels when [comp] is a solid round blob.
  static (double, double, double)? _asBlob(List<int> comp, int w, double ppm) {
    var minx = 1 << 30, maxx = -1, miny = 1 << 30, maxy = -1;
    var sx = 0.0, sy = 0.0;
    for (final i in comp) {
      final x = i % w, y = i ~/ w;
      minx = min(minx, x);
      maxx = max(maxx, x);
      miny = min(miny, y);
      maxy = max(maxy, y);
      sx += x + 0.5;
      sy += y + 0.5;
    }
    final bwPx = maxx - minx + 1, bhPx = maxy - miny + 1;
    final minD = minDiameterMm * ppm, maxD = maxDiameterMm * ppm;
    if (bwPx < minD || bhPx < minD || bwPx > maxD || bhPx > maxD) return null;
    final aspect = bwPx / bhPx;
    if (aspect < 0.7 || aspect > 1.43) return null;
    final fill = comp.length / (pi * bwPx * bhPx / 4);
    if (fill < 0.62 || fill > 1.2) return null;
    return (sx / comp.length, sy / comp.length, sqrt(comp.length / pi));
  }

  /// Pixels of the connected dark piece that holds [start] (marked as seen),
  /// or null when it is too small or too big to be a ring.
  static List<int>? _component(Uint8List dark, Uint8List seen, int w, int h, int start) {
    final out = <int>[];
    final queue = Queue<int>()..add(start);
    seen[start] = 1;
    while (queue.isNotEmpty) {
      final i = queue.removeFirst();
      out.add(i);
      if (out.length > 400000) return null;
      final x = i % w, y = i ~/ w;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final nx = x + dx;
          if ((dx == 0 && dy == 0) || nx < 0 || nx >= w) continue;
          final j = ny * w + nx;
          if (dark[j] != 0 && seen[j] == 0) {
            seen[j] = 1;
            queue.add(j);
          }
        }
      }
    }
    return out.length < 25 ? null : out;
  }

  /// (cx, cy, r) in the box's pixels when [comp] holds a whole round ring,
  /// even with writing attached to it.
  static (double, double, double)? _asRing(
    List<int> comp,
    int w,
    Uint8List inside,
    int h,
    double ppm,
  ) {
    // Take at most ~5000 of its pixels.
    final step = max(1, comp.length ~/ 5000);
    final xs = <double>[], ys = <double>[];
    for (var k = 0; k < comp.length; k += step) {
      final i = comp[k];
      xs.add(i % w + 0.5);
      ys.add(i ~/ w + 0.5);
    }
    final minD = minDiameterMm * ppm, maxD = maxDiameterMm * ppm;
    final direct = _fitCircle(xs, ys);
    if (direct != null) {
      final ok = _ringOk(xs, ys, direct, minD, maxD, w, h, inside);
      if (ok != null) return ok;
    }
    final fit = _ransac(xs, ys, minD / 2, maxD / 2);
    if (fit == null) return null;
    return _ringOk(xs, ys, fit, minD, maxD, w, h, inside);
  }

  /// The circle when the pixels near it form a whole, clean ring; else null.
  static (double, double, double)? _ringOk(
    List<double> xs,
    List<double> ys,
    (double, double, double) c,
    double minD,
    double maxD,
    int w,
    int h,
    Uint8List inside,
  ) {
    final (cx, cy, r) = c;
    if (r < minD / 2 - 1 || r > maxD / 2) return null;
    final tol = max(2.5, 0.08 * r);
    final bins = List<bool>.filled(48, false);
    var near = 0, interior = 0;
    var sum2 = 0.0;
    for (var k = 0; k < xs.length; k++) {
      final dx = xs[k] - cx, dy = ys[k] - cy;
      final d = sqrt(dx * dx + dy * dy);
      if (d < 0.6 * r) interior++;
      if ((d - r).abs() > tol) continue;
      near++;
      sum2 += (d - r) * (d - r);
      var a = atan2(dy, dx);
      if (a < 0) a += 2 * pi;
      bins[min(47, (a / (2 * pi) * 48).floor())] = true;
    }
    if (near < 20) return null;
    if (sqrt(sum2 / near) > max(2.2, 0.10 * r)) return null;
    // all around (a closed ring), with nothing inked inside
    if (bins.where((b) => b).length < 44) return null;
    if (interior > 0.03 * xs.length) return null;
    // The whole circle, and a margin around it, is on the mold.
    for (var s = 0; s < 36; s++) {
      final a = 2 * pi * s / 36;
      final px = (cx + (r + 4) * cos(a)).floor(), py = (cy + (r + 4) * sin(a)).floor();
      if (px < 0 || py < 0 || px >= w || py >= h || inside[py * w + px] == 0) {
        return null;
      }
    }
    return c;
  }

  /// Best circle through three random points, by how many pixels it passes
  /// through: finds the ring among strokes attached to it.
  static (double, double, double)? _ransac(
    List<double> xs,
    List<double> ys,
    double rMin,
    double rMax,
  ) {
    final n = xs.length;
    if (n < 30) return null;
    final rnd = Random(7);
    (double, double, double)? best;
    var bestCount = 0;
    for (var it = 0; it < 400; it++) {
      final i = rnd.nextInt(n), j = rnd.nextInt(n), k = rnd.nextInt(n);
      final c = _circle3(xs[i], ys[i], xs[j], ys[j], xs[k], ys[k]);
      if (c == null || c.$3 < rMin || c.$3 > rMax) continue;
      final tol = max(2.5, 0.05 * c.$3);
      var count = 0;
      for (var m = 0; m < n; m++) {
        final d = sqrt(pow(xs[m] - c.$1, 2) + pow(ys[m] - c.$2, 2));
        if ((d - c.$3).abs() <= tol) count++;
      }
      if (count > bestCount) {
        bestCount = count;
        best = c;
      }
    }
    if (best == null || bestCount < 0.3 * n) return null;
    // Refit on the pixels near the best circle.
    final tol = max(2.5, 0.05 * best.$3);
    final fx = <double>[], fy = <double>[];
    for (var m = 0; m < n; m++) {
      final d = sqrt(pow(xs[m] - best.$1, 2) + pow(ys[m] - best.$2, 2));
      if ((d - best.$3).abs() <= tol) {
        fx.add(xs[m]);
        fy.add(ys[m]);
      }
    }
    return _fitCircle(fx, fy) ?? best;
  }

  static (double, double, double)? _circle3(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    final d = 2 * (x1 * (y2 - y3) + x2 * (y3 - y1) + x3 * (y1 - y2));
    if (d.abs() < 1e-6) return null;
    final a = x1 * x1 + y1 * y1, b = x2 * x2 + y2 * y2, c = x3 * x3 + y3 * y3;
    final ux = (a * (y2 - y3) + b * (y3 - y1) + c * (y1 - y2)) / d;
    final uy = (a * (x3 - x2) + b * (x1 - x3) + c * (x2 - x1)) / d;
    return (ux, uy, sqrt(pow(x1 - ux, 2) + pow(y1 - uy, 2)));
  }

  /// Least-squares circle through the points (centred, algebraic).
  static (double, double, double)? _fitCircle(List<double> xs, List<double> ys) {
    final n = xs.length;
    var mx = 0.0, my = 0.0;
    for (var i = 0; i < n; i++) {
      mx += xs[i];
      my += ys[i];
    }
    mx /= n;
    my /= n;
    var suu = 0.0, suv = 0.0, svv = 0.0;
    var suuu = 0.0, svvv = 0.0, suvv = 0.0, svuu = 0.0;
    for (var i = 0; i < n; i++) {
      final u = xs[i] - mx, v = ys[i] - my;
      suu += u * u;
      suv += u * v;
      svv += v * v;
      suuu += u * u * u;
      svvv += v * v * v;
      suvv += u * v * v;
      svuu += v * u * u;
    }
    final det = suu * svv - suv * suv;
    if (det.abs() < 1e-9) return null;
    final b1 = 0.5 * (suuu + suvv), b2 = 0.5 * (svvv + svuu);
    final uc = (b1 * svv - b2 * suv) / det;
    final vc = (suu * b2 - suv * b1) / det;
    final cx = mx + uc, cy = my + vc;
    var rsum = 0.0;
    for (var i = 0; i < n; i++) {
      rsum += sqrt(pow(xs[i] - cx, 2) + pow(ys[i] - cy, 2));
    }
    return (cx, cy, rsum / n);
  }

  /// 1 inside the polygon (even-odd), on the bounding box's pixel grid.
  static Uint8List _fillPolygon(
    List<Point2D> poly,
    double ppm,
    int bx,
    int by,
    int bw,
    int bh,
  ) {
    final out = Uint8List(bw * bh);
    final n = poly.length;
    for (var y = 0; y < bh; y++) {
      final py = by + y + 0.5;
      final xsCross = <double>[];
      for (var i = 0; i < n; i++) {
        final a = poly[i], b = poly[(i + 1) % n];
        final ay = a.y * ppm, byy = b.y * ppm;
        if ((ay > py) == (byy > py)) continue;
        xsCross.add(a.x * ppm + (py - ay) * (b.x * ppm - a.x * ppm) / (byy - ay));
      }
      xsCross.sort();
      for (var k = 0; k + 1 < xsCross.length; k += 2) {
        final from = max(0, (xsCross[k] - bx - 0.5).ceil());
        final to = min(bw - 1, (xsCross[k + 1] - bx - 0.5).floor());
        for (var x = from; x <= to; x++) {
          out[y * bw + x] = 1;
        }
      }
    }
    return out;
  }
}
