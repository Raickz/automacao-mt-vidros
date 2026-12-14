import 'dart:math';

import 'hole_detector.dart';
import 'homography.dart';
import 'mold_outline.dart';

/// The piece at its final size ([sized], before the margin) with its holes
/// ((fx, fy) as a fraction of [sized], Ø in mm) and the cutting margin. The
/// holes stay where they are on the mold: a margin grows (or shrinks) the
/// glass around them, it does not drag them along.
MoldOutline placeHolesAndMargin(
  MoldOutline sized,
  List<(double, double, double)> holes,
  double marginMm,
) {
  final s = sized.normalized();
  var o = s.withHoles([
    for (final h in holes)
      Hole(h.$1 * s.width, h.$2 * s.height, h.$3 / 2).polygon(),
  ]);
  if (marginMm != 0) o = o.offset(marginMm).normalized();
  return o;
}

/// Where the point (x, y) of the final piece (with the margin, as made by
/// [placeHolesAndMargin]) falls on [sized], as a fraction of its size.
(double, double) holeFraction(
  MoldOutline sized,
  double marginMm,
  double x,
  double y,
) {
  final s = sized.normalized();
  var dx = 0.0, dy = 0.0;
  if (marginMm != 0) {
    final g = s.offset(marginMm);
    dx = -g.minX;
    dy = -g.minY;
  }
  final w = s.width <= 0 ? 1.0 : s.width, h = s.height <= 0 ? 1.0 : s.height;
  return ((x - dx) / w, (y - dy) / h);
}

/// Where the point (x, y) of a traced outline falls on the piece the editor
/// sizes, as a fraction of the box of [styled] (the same outline with the
/// edge options applied: straight edges, circle). The typed size measures
/// that box, not the traced one, whose outermost pixel steps sit ~1 mm
/// further out on each side: holes measured on the traced box landed ~1 mm
/// off, and moved again when an edge option was switched.
(double, double) styledFraction(MoldOutline styled, double x, double y) {
  final w = styled.width <= 0 ? 1.0 : styled.width;
  final h = styled.height <= 0 ? 1.0 : styled.height;
  return ((x - styled.minX) / w, (y - styled.minY) / h);
}

/// The inverse of [styledFraction]: the point of the traced outline at
/// (fx, fy) of the box of [styled].
Point2D styledPoint(MoldOutline styled, double fx, double fy) =>
    Point2D(styled.minX + fx * styled.width, styled.minY + fy * styled.height);

/// Checks the holes of the final piece [o] before cutting: a hole outside the
/// glass or crossing its border, two holes that touch, and (when the glass
/// thickness [glassMm] is known) the usual rules for tempered glass: hole at
/// least as wide as the glass is thick, and at least 2x the thickness of
/// glass between the hole and the edge or the next hole. Lines in Portuguese
/// for the user; empty when all is fine.
List<String> holeProblems(MoldOutline o, {double? glassMm}) {
  if (o.holes.isEmpty || o.points.length < 3) return const [];
  final e = glassMm != null && glassMm.isFinite && glassMm > 0 ? glassMm : null;
  final holes = [for (final h in o.holes) Hole.fromPolygon(h)];
  final out = <String>[];
  String n(int i) => 'Furo ${i + 1} (Ø ${_mm(holes[i].diameter)})';
  for (var i = 0; i < holes.length; i++) {
    final h = holes[i];
    if (!h.x.isFinite || !h.y.isFinite || !h.r.isFinite || h.r <= 0) {
      out.add('${n(i)}: posição ou diâmetro inválido.');
      continue;
    }
    final inside = _inside(o.points, h.x, h.y);
    final gap = _borderDistance(o.points, h.x, h.y) - h.r;
    if (!inside) {
      out.add('${n(i)} está fora da peça.');
    } else if (gap <= 0) {
      out.add('${n(i)} corta a borda da peça.');
    } else if (e != null && gap < 2 * e) {
      out.add(
        '${n(i)} fica a ${_mm(gap)} mm da borda: para vidro temperado de '
        '${_mm(e)} mm o usual é pelo menos ${_mm(2 * e)} mm (2x a espessura).',
      );
    }
    if (e != null && h.diameter < e) {
      out.add(
        '${n(i)} é menor que a espessura do vidro (${_mm(e)} mm): o temperado '
        'costuma pedir furo de pelo menos a espessura.',
      );
    }
    for (var j = i + 1; j < holes.length; j++) {
      final k = holes[j];
      final d = sqrt(pow(h.x - k.x, 2) + pow(h.y - k.y, 2)) - h.r - k.r;
      if (d <= 0) {
        out.add('Furo ${i + 1} e furo ${j + 1} se encostam.');
      } else if (e != null && d < 2 * e) {
        out.add(
          'Furo ${i + 1} e furo ${j + 1} ficam a ${_mm(d)} mm um do outro: '
          'o usual no temperado é pelo menos ${_mm(2 * e)} mm.',
        );
      }
    }
  }
  return out;
}

String _mm(double v) =>
    v.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '').replaceAll('.', ',');

bool _inside(List<Point2D> p, double x, double y) {
  var c = false;
  for (var i = 0, j = p.length - 1; i < p.length; j = i++) {
    if ((p[i].y > y) != (p[j].y > y) &&
        x < (p[j].x - p[i].x) * (y - p[i].y) / (p[j].y - p[i].y) + p[i].x) {
      c = !c;
    }
  }
  return c;
}

double _borderDistance(List<Point2D> p, double x, double y) {
  var best = double.infinity;
  for (var i = 0; i < p.length; i++) {
    final a = p[i], b = p[(i + 1) % p.length];
    final ex = b.x - a.x, ey = b.y - a.y;
    final l2 = ex * ex + ey * ey;
    var t = l2 == 0 ? 0.0 : ((x - a.x) * ex + (y - a.y) * ey) / l2;
    t = t.clamp(0.0, 1.0);
    final dx = a.x + ex * t - x, dy = a.y + ey * t - y;
    best = min(best, sqrt(dx * dx + dy * dy));
  }
  return best;
}
