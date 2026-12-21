import 'dart:math';
import 'dart:typed_data';

import '../models/mold_board_spec.dart';
import 'contour_extractor.dart';
import 'homography.dart';
import 'mask_ops.dart';
import 'polyline_simplifier.dart';

/// Where the camera was when the photo was taken, in board millimeters: the
/// point of the board plane directly below the camera, and its height above
/// the board.
class CameraPose {
  final Point2D nadirMm;
  final double heightMm;

  const CameraPose({required this.nadirMm, required this.heightMm});
}

/// The 4 markers sit on the board's plane, so the photo gives a flat map of
/// that plane. A mold has thickness: its top face is closer to the camera
/// than the board, so it looks bigger than it is (a 35mm door seen from 2.5m
/// looks 1.4% larger, about 2cm on a 1.4m piece). Knowing where the camera
/// was, the top outline can be shrunk back toward the point under the camera.
class CameraPoseEstimator {
  /// Recovers the camera position from the board homography. The focal length
  /// is not in the photo, so a typical phone main camera is assumed
  /// ([MoldBoardSpec.assumedFocalRatio]); the result is a distance good to
  /// about +-20%, which is plenty to correct a few millimeters of parallax.
  /// Returns null when the numbers make no physical sense.
  static CameraPose? estimate({
    required Homography pixelToMm,
    required int width,
    required int height,
    double focalRatio = MoldBoardSpec.assumedFocalRatio,
  }) {
    final f = focalRatio * max(width, height);
    final cx = width / 2, cy = height / 2;
    final hm = pixelToMm.invert().rowMajor; // board mm -> photo px

    // M = K^-1 * H. For a plane at z=0, M's columns are r1, r2 and t up to scale.
    List<double> column(int j) {
      final a = hm[j], b = hm[3 + j], c = hm[6 + j];
      return [(a - cx * c) / f, (b - cy * c) / f, c];
    }

    double norm(List<double> v) =>
        sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    double dot(List<double> a, List<double> b) =>
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    List<double> scale(List<double> v, double k) => [
      v[0] * k,
      v[1] * k,
      v[2] * k,
    ];

    final m1 = column(0), m2 = column(1), m3 = column(2);
    final lambda = 2 / (norm(m1) + norm(m2));
    var r1 = scale(m1, lambda);
    var r2 = scale(m2, lambda);
    var t = scale(m3, lambda);
    if (t[2] < 0) {
      r1 = scale(r1, -1);
      r2 = scale(r2, -1);
      t = scale(t, -1);
    }

    // Make r1, r2 an orthonormal pair (the 4-point homography is noisy).
    r1 = scale(r1, 1 / norm(r1));
    final proj = dot(r2, r1);
    r2 = [r2[0] - proj * r1[0], r2[1] - proj * r1[1], r2[2] - proj * r1[2]];
    r2 = scale(r2, 1 / norm(r2));
    final r3 = [
      r1[1] * r2[2] - r1[2] * r2[1],
      r1[2] * r2[0] - r1[0] * r2[2],
      r1[0] * r2[1] - r1[1] * r2[0],
    ];

    // Camera center in board coordinates: C = -R^T t.
    final cxw = -dot(r1, t), cyw = -dot(r2, t), czw = -dot(r3, t);
    final h = czw.abs();
    if (!cxw.isFinite || !cyw.isFinite || !h.isFinite || h < 300 || h > 30000) {
      return null;
    }
    return CameraPose(nadirMm: Point2D(cxw, cyw), heightMm: h);
  }

  /// Thickest mold corrected. Molds are cardboard, MDF or a door (up to
  /// ~5 cm); a value above this is a typo ("350" for 35 mm, or cm typed as
  /// mm) and would shrink the outline by >10% without anyone noticing.
  static const maxThicknessMm = 100.0;

  /// Brings marks drawn on the mold's top face (the holes' marker rings)
  /// down to the board: the top face is seen scaled by k = h / (h - t) away
  /// from the point under the camera, so each point moves back by 1 / k.
  /// Unlike [correctForThickness] (made for the silhouette, whose edges may be
  /// the top or the base) this is a pure scaling: a ring stays a ring with
  /// its centre and diameter exact. Without pose or thickness the points are
  /// returned untouched.
  static List<Point2D> topFaceToBoard(
    List<Point2D> points,
    CameraPose? pose,
    double? thicknessMm,
  ) {
    if (pose == null || !isPlausibleThickness(thicknessMm, pose)) {
      return points;
    }
    final s = (pose.heightMm - thicknessMm!) / pose.heightMm;
    final nx = pose.nadirMm.x, ny = pose.nadirMm.y;
    return [
      for (final p in points) Point2D(nx + (p.x - nx) * s, ny + (p.y - ny) * s),
    ];
  }

  /// Whether [thicknessMm] is one the correction will apply.
  static bool isPlausibleThickness(double? thicknessMm, CameraPose? pose) =>
      thicknessMm != null &&
      thicknessMm.isFinite &&
      thicknessMm > 0 &&
      thicknessMm <= maxThicknessMm &&
      (pose == null || thicknessMm < pose.heightMm / 2);

  /// Recovers the mold's real outline (its base, on the board) from the
  /// silhouette seen in the photo.
  ///
  /// Seen from the camera, a mold of thickness t shows its top face scaled
  /// away from the point under the camera by k = h / (h - t), plus the side
  /// faces between top and base. So on the side facing away from the camera
  /// the silhouette ends at the (enlarged) top face, and on the side facing
  /// the camera it ends at the base. Both cases are undone by keeping only the
  /// silhouette points that, scaled out by k, are still inside the silhouette:
  /// base = silhouette ∩ S⁻¹(silhouette). Simply shrinking everything would
  /// over-correct the camera side.
  ///
  /// Done on a raster of the outline (up to 4 px/mm). Without pose or
  /// thickness the outline is returned untouched.
  static List<Point2D> correctForThickness(
    List<Point2D> contour,
    CameraPose? pose,
    double? thicknessMm,
  ) {
    if (pose == null || !isPlausibleThickness(thicknessMm, pose)) {
      return contour;
    }
    if (contour.length < 3) return contour;
    // The screens ask for the same correction several times per rebuild:
    // remember the last answer (the raster below takes a few hundred ms).
    final last = _last;
    if (last != null &&
        identical(last.contour, contour) &&
        last.nadirX == pose.nadirMm.x &&
        last.nadirY == pose.nadirMm.y &&
        last.height == pose.heightMm &&
        last.thickness == thicknessMm) {
      return last.result;
    }
    final result = _correct(contour, pose, thicknessMm!);
    _last = (
      contour: contour,
      nadirX: pose.nadirMm.x,
      nadirY: pose.nadirMm.y,
      height: pose.heightMm,
      thickness: thicknessMm,
      result: result,
    );
    return result;
  }

  static ({
    List<Point2D> contour,
    double nadirX,
    double nadirY,
    double height,
    double thickness,
    List<Point2D> result,
  })?
  _last;

  static List<Point2D> _correct(
    List<Point2D> contour,
    CameraPose pose,
    double thicknessMm,
  ) {
    final k = pose.heightMm / (pose.heightMm - thicknessMm);

    // Raster resolution: 1 px/mm snapped every edge to a whole millimeter
    // (a 250.6 mm side came out 250.9 or 249.9 — up to 1 mm off). As fine as
    // [_maxRasterPixels] allows, up to [_maxPixelsPerMm].
    final minX = contour.map((p) => p.x).reduce(min);
    final minY = contour.map((p) => p.y).reduce(min);
    final maxX = contour.map((p) => p.x).reduce(max);
    final maxY = contour.map((p) => p.y).reduce(max);
    final area = max(1.0, (maxX - minX + 6) * (maxY - minY + 6));
    final s = sqrt(_maxRasterPixels / area).clamp(1.0, _maxPixelsPerMm);
    final scaled = [for (final p in contour) Point2D(p.x * s, p.y * s)];
    final nx = pose.nadirMm.x * s, ny = pose.nadirMm.y * s;

    final x0 = (minX * s).floor() - 3;
    final y0 = (minY * s).floor() - 3;
    final w = (maxX * s).ceil() + 3 - x0;
    final h = (maxY * s).ceil() + 3 - y0;
    // Each row of the base is the silhouette's span on that row intersected
    // with the span, scaled back by 1/k, of the row the camera sees k times
    // farther out. Both spans come straight from the polygon (no second
    // raster lookup), so the only rounding left is the pixel grid itself.
    final base = Uint8List(w * h);
    final here = <double>[], there = <double>[];
    for (var y = 0; y < h; y++) {
      final cy = y0 + y + 0.5;
      _crossings(scaled, cy, here);
      if (here.length < 2) continue;
      _crossings(scaled, ny + (cy - ny) * k, there);
      if (there.length < 2) continue;
      for (var j = 0; j < there.length; j++) {
        there[j] = nx + (there[j] - nx) / k;
      }
      var i = 0, j = 0;
      while (i + 1 < here.length && j + 1 < there.length) {
        final lo = max(here[i], there[j]);
        final hi = min(here[i + 1], there[j + 1]);
        if (lo < hi) {
          final from = max(0, (lo - x0 - 0.5).ceil());
          final to = min(w - 1, (hi - x0 - 0.5).floor());
          for (var x = from; x <= to; x++) {
            base[y * w + x] = 1;
          }
        }
        if (here[i + 1] < there[j + 1]) {
          i += 2;
        } else {
          j += 2;
        }
      }
    }

    final largest = labelLargest(base, w, h);
    if (largest.bestCount < 16 * s * s) return contour;
    final labels = largest.labels, best = largest.bestLabel;
    final boundary = ContourExtractor.traceBoundary(
      (x, y) => x >= 0 && y >= 0 && x < w && y < h && labels[y * w + x] == best,
      w,
      h,
    );
    final mm = [
      for (final p in ContourExtractor.boundaryToMillimeters(boundary, 1))
        Point2D((p.x + x0) / s, (p.y + y0) / s),
    ];
    return PolylineSimplifier.simplify(mm, 0.8);
  }

  /// Finest raster [correctForThickness] uses (0.25 mm per pixel).
  static const _maxPixelsPerMm = 4.0;

  /// Raster size cap for [correctForThickness] (mask + labels + flood-fill
  /// stack ≈ 9 bytes per pixel, ~36 MB): a 700 × 250 mold gets the full 4 px/mm,
  /// a 3 × 2 m one ~1.15 px/mm.
  static const _maxRasterPixels = 4000000.0;

  /// Sorted x where the horizontal line at [y] crosses [polygon] (even-odd:
  /// consecutive pairs are the inside spans), written into [out].
  static void _crossings(List<Point2D> polygon, double y, List<double> out) {
    out.clear();
    for (var i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
      final a = polygon[i], b = polygon[j];
      if ((a.y > y) != (b.y > y)) {
        out.add(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y));
      }
    }
    out.sort();
    if (out.length.isOdd) out.removeLast();
  }
}
