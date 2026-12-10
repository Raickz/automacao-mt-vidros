import 'hole_detector.dart';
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
