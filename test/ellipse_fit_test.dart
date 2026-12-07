import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_reader.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_writer.dart';

/// A circle or ellipse traced like a photo: ~2 mm points, plus bumps (a
/// shadow, a joint, a reflection) and a little noise.
List<Point2D> traced(
  double a,
  double b, {
  double angle = 0,
  bool bumps = true,
}) {
  final n = (pi * (a + b) / 2).round();
  var seed = 11;
  double noise() {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return (seed / 0x7fffffff - 0.5) * 1.0; // +-0.5 mm
  }

  final ca = cos(angle), sa = sin(angle);
  return [
    for (var i = 0; i < n; i++)
      () {
        final t = 2 * pi * i / n;
        // Bumps: 9 mm out near 40 degrees, 12 mm out near 200, a dent of 7.
        var extra = 0.0;
        if (bumps) {
          double g(double c, double w) => exp(-pow((t - c) / w, 2).toDouble());
          extra = 9 * g(0.7, 0.05) + 12 * g(3.5, 0.08) - 7 * g(5.2, 0.04);
        }
        final x = (a + extra) * cos(t) + noise();
        final y = (b + extra) * sin(t) + noise();
        return Point2D(500 + x * ca - y * sa, 500 + x * sa + y * ca);
      }(),
  ];
}

void main() {
  ovalTests();
  test(
    'redondo com um lado reto não vira círculo inteiro (vidro sairia maior)',
    () {
      // Round table r = 500 mm with a straight cut 12 mm deep (chord ~ 22 cm),
      // traced with +-0.5 mm noise. Before, the fit closed the circle there and
      // the glass came out 12 mm bigger on that side.
      for (final (r, sag) in [(500.0, 12.0), (600.0, 15.0), (150.0, 3.0)]) {
        final pts = <Point2D>[];
        var seed = 5;
        double noise() {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          return (seed / 0x7fffffff - 0.5) * 1.0;
        }

        final n = (2 * pi * r / 2).round();
        for (var i = 0; i < n; i++) {
          final t = 2 * pi * i / n;
          final y = min(r * sin(t), r - sag);
          pts.add(Point2D(1000 + r * cos(t) + noise(), 1000 + y + noise()));
        }
        final o = MoldOutline(pts).regularized();
        final bottom = o.points.map((p) => p.y).reduce(max) - 1000;
        expect(bottom, closeTo(r - sag, 3.0), reason: 'r=$r, reto de $sag mm');
      }
    },
  );
  test('círculo de 1 m com calombos e ruído vira círculo exato', () {
    final raw = MoldOutline(traced(500, 500));
    final r = raw.regularized();
    expect(r.points.length, greaterThan(100));
    var minR = double.infinity, maxR = 0.0;
    for (final p in r.points) {
      final d = sqrt(pow(p.x - 500, 2) + pow(p.y - 500, 2));
      minR = min(minR, d);
      maxR = max(maxR, d);
    }
    expect(maxR - minR, lessThan(0.1)); // exact circle
    expect((minR + maxR) / 2, closeTo(500, 4)); // not blown up by the bumps
    expect(r.width, closeTo(r.height, 0.2));
  });

  test('elipse inclinada com calombos vira elipse exata, no mesmo tamanho', () {
    final r = MoldOutline(traced(700, 450, angle: 0.5)).regularized();
    // Every point satisfies the same ellipse equation (rotated frame).
    final cx =
        r.points.map((p) => p.x).reduce((a, b) => a + b) / r.points.length;
    final cy =
        r.points.map((p) => p.y).reduce((a, b) => a + b) / r.points.length;
    const ang = 0.5;
    var worst = 0.0;
    for (final p in r.points) {
      final x = (p.x - cx) * cos(ang) + (p.y - cy) * sin(ang);
      final y = -(p.x - cx) * sin(ang) + (p.y - cy) * cos(ang);
      worst = max(worst, (sqrt(pow(x / 700, 2) + pow(y / 450, 2)) - 1).abs());
    }
    expect(worst, lessThan(0.012)); // axes within ~8 mm of the real ones
  });

  test('o .sag do círculo sai com poucos arcos G3 e raio certo', () {
    final r = MoldOutline(traced(500, 500)).regularized().normalized();
    final s = SagWriter.write(
      r.points,
      rectWidth: 1100,
      rectHeight: 1100,
      padMm: 50,
    );
    final prims = SagReader.parse(s)!.primitives;
    expect(prims.where((p) => p.kind == 1).length, 0);
    expect(prims.length, lessThanOrEqualTo(8));
    for (final p in prims.where((p) => p.kind >= 2)) {
      expect(p.r, closeTo(500, 6));
    }
  });

  test('o que NÃO é elipse continua como está', () {
    // A 1000 x 600 rectangle with 60 mm rounded corners.
    final pts = <Point2D>[];
    void arc(double cx, double cy, double a0) {
      for (var k = 0; k <= 30; k++) {
        final a = a0 + (pi / 2) * k / 30;
        pts.add(Point2D(cx + 60 * cos(a), cy + 60 * sin(a)));
      }
    }

    arc(940, 60, -pi / 2);
    arc(940, 540, 0);
    arc(60, 540, pi / 2);
    arc(60, 60, pi);
    final r = MoldOutline(pts).regularized();
    final xs = r.points.map((p) => p.x), ys = r.points.map((p) => p.y);
    expect(xs.reduce(max) - xs.reduce(min), closeTo(1000, 6));
    expect(ys.reduce(max) - ys.reduce(min), closeTo(600, 6));
    // Still has its straight sides: points on the middle of the top edge.
    expect(
      r.points.any((p) => (p.y - 0).abs() < 1 && (p.x - 500).abs() < 5),
      isTrue,
    );
    // And a plain rectangle stays a rectangle.
    final rect = MoldOutline([
      for (var x = 0.0; x < 800; x += 2) Point2D(x, 0),
      for (var y = 0.0; y < 500; y += 2) Point2D(800, y),
      for (var x = 800.0; x > 0; x -= 2) Point2D(x, 500),
      for (var y = 500.0; y > 0; y -= 2) Point2D(0, y),
    ]).regularized();
    expect(rect.points.length, 4);
  });
}

void ovalTests() {
  test('círculo medido com 4% de deformação: avisa os eixos e deixa forçar círculo', () {
    // A circle stretched 4% along one diagonal, like crooked QR markers do.
    final base = traced(500, 500);
    const k = 0.04;
    final sheared = [
      for (final p in base)
        () {
          final x = p.x - 500, y = p.y - 500;
          final d = (x + y) / sqrt(2); // along the diagonal
          final f = 1 + k * d.abs() / 500 * 0; // keep it affine below
          final ex = x + (d * k) / sqrt(2) * f, ey = y + (d * k) / sqrt(2) * f;
          return Point2D(500 + ex, 500 + ey);
        }(),
    ];
    final o = MoldOutline(sheared);
    final ax = o.ovalAxes!;
    expect(ax.a / ax.b, closeTo(1.04, 0.01));
    final auto = o.regularized(); // stays an ellipse: it is what was measured
    final forced = o.regularized(circle: true);
    final ra = forced.points
        .map((p) => sqrt(pow(p.x - 500, 2) + pow(p.y - 500, 2)))
        .toList();
    expect(ra.reduce(max) - ra.reduce(min), lessThan(1.0));
    expect(auto.points.length, greaterThan(100));
    expect(
      o.styled(regular: true, circle: true).width,
      closeTo(o.styled(regular: true, circle: true).height, 0.3),
    );
  });
}
