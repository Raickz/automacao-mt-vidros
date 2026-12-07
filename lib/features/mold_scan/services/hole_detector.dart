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

  /// [notes], when given, receives a line for the user about each ring
  /// drawn with two lines (see [mergeConcentric]).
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
    for (var y = 0; y < bh; y++) {
      for (var x = 0; x < bw; x++) {
        final px = image.getPixel(bx + x, by + y);
        final r = px.r.toInt(), g = px.g.toInt(), b = px.b.toInt();
        final i = y * bw + x;
        lum[i] = ((299 * r + 587 * g + 114 * b) ~/ 1000);
        chroma[i] = max(r, max(g, b)) - min(r, min(g, b));
        if (inside[i] != 0 && (x + y * 3) % 7 == 0) sample.add(lum[i]);
      }
    }
    if (sample.length < 200) return const [];
    sample.sort();
    final wood = sample[sample.length ~/ 2];
    if (wood < 60) return const []; // too dark a mold to see marker on
    final limit = wood * 0.40;

    final dark = Uint8List(bw * bh);
    for (var i = 0; i < dark.length; i++) {
      if (inside[i] != 0 && lum[i] < limit && chroma[i] < 80) dark[i] = 1;
    }

    final seen = Uint8List(bw * bh);
    final holes = <Hole>[];
    for (var start = 0; start < dark.length; start++) {
      if (dark[start] == 0 || seen[start] != 0) continue;
      final comp = _component(dark, seen, bw, bh, start);
      if (comp == null) continue;
      final hole = _asRing(comp, bw, inside, bh, ppm);
      if (hole == null) continue;
      holes.add(
        Hole(
          (bx + hole.$1 + 0.5) / ppm,
          (by + hole.$2 + 0.5) / ppm,
          hole.$3 / ppm,
        ),
      );
    }
    final merged = mergeConcentric(holes, notes: notes);
    merged.sort((a, b) => a.x != b.x ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
    return merged;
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

  /// Pixels of the connected dark piece that holds [start] (marked as seen),
  /// or null when it is too small or too big to be a ring.
  static List<int>? _component(
    Uint8List dark,
    Uint8List seen,
    int w,
    int h,
    int start,
  ) {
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

  /// (cx, cy, r) in the box's pixels when [comp] is a whole round ring.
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
    var minx = 1 << 30, maxx = -1, miny = 1 << 30, maxy = -1;
    for (var k = 0; k < comp.length; k += step) {
      final i = comp[k];
      final x = i % w, y = i ~/ w;
      xs.add(x + 0.5);
      ys.add(y + 0.5);
      minx = min(minx, x);
      maxx = max(maxx, x);
      miny = min(miny, y);
      maxy = max(maxy, y);
    }
    final bwPx = maxx - minx + 1, bhPx = maxy - miny + 1;
    final minD = minDiameterMm * ppm, maxD = maxDiameterMm * ppm;
    if (bwPx < minD || bhPx < minD || bwPx > maxD || bhPx > maxD) return null;
    final aspect = bwPx / bhPx;
    if (aspect < 0.78 || aspect > 1.28) return null;

    final fit = _fitCircle(xs, ys);
    if (fit == null) return null;
    final (cx, cy, r) = fit;
    if (r < minD / 2 - 1 || r > maxD / 2) return null;

    // Every pixel about the same distance from the centre...
    var sum2 = 0.0;
    var interior = 0;
    final bins = List<bool>.filled(48, false);
    for (var k = 0; k < xs.length; k++) {
      final dx = xs[k] - cx, dy = ys[k] - cy;
      final d = sqrt(dx * dx + dy * dy);
      sum2 += (d - r) * (d - r);
      if (d < 0.5 * r) interior++;
      var a = atan2(dy, dx);
      if (a < 0) a += 2 * pi;
      bins[min(47, (a / (2 * pi) * 48).floor())] = true;
    }
    final std = sqrt(sum2 / xs.length);
    if (std > max(2.2, 0.10 * r)) return null;
    // ...all around it (a closed ring)...
    if (bins.where((b) => b).length < 44) return null;
    // ...and nothing dark inside.
    if (interior > 0.02 * xs.length) return null;
    // The whole circle, and a margin around it, is on the mold.
    for (var s = 0; s < 36; s++) {
      final a = 2 * pi * s / 36;
      final px = (cx + (r + 4) * cos(a)).floor(),
          py = (cy + (r + 4) * sin(a)).floor();
      if (px < 0 || py < 0 || px >= w || py >= h || inside[py * w + px] == 0) {
        return null;
      }
    }
    return (cx, cy, r);
  }

  /// Least-squares circle through the points (centred, algebraic).
  static (double, double, double)? _fitCircle(
    List<double> xs,
    List<double> ys,
  ) {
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
        xsCross.add(
          a.x * ppm + (py - ay) * (b.x * ppm - a.x * ppm) / (byy - ay),
        );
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
