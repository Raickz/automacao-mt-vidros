import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/hole_detector.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_catalog.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/services/hole_layout.dart';

/// True when two edges of the closed outline cross (not just touch at a
/// shared vertex): the cutting table would cut a figure eight.
bool selfIntersects(MoldOutline o) {
  final p = o.points, n = p.length;
  double cross(Point2D a, Point2D b, Point2D c) =>
      (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
  for (var i = 0; i < n; i++) {
    final a = p[i], b = p[(i + 1) % n];
    for (var j = i + 2; j < n; j++) {
      if (i == 0 && j == n - 1) continue;
      final c = p[j], d = p[(j + 1) % n];
      final d1 = cross(a, b, c), d2 = cross(a, b, d);
      final d3 = cross(c, d, a), d4 = cross(c, d, b);
      if (((d1 > 1e-9 && d2 < -1e-9) || (d1 < -1e-9 && d2 > 1e-9)) &&
          ((d3 > 1e-9 && d4 < -1e-9) || (d3 < -1e-9 && d4 > 1e-9))) {
        return true;
      }
    }
  }
  return false;
}

void main() {
  group('margem de corte (offset)', () {
    test('retângulo de 4 cantos cresce a margem inteira em cada lado', () {
      const r = MoldOutline([
        Point2D(0, 0),
        Point2D(700, 0),
        Point2D(700, 250),
        Point2D(0, 250),
      ]);
      final g = r.offset(3).normalized();
      expect(g.width, closeTo(706, 0.01));
      expect(g.height, closeTo(256, 0.01));
      final s = r.offset(-2).normalized();
      expect(s.width, closeTo(696, 0.01));
      expect(s.height, closeTo(246, 0.01));
    });

    test('lados do L continuam paralelos e a margem certa', () {
      final l = MoldCatalog.all
          .firstWhere((m) => m.name == 'Forma em L')
          .outline()
          .resized(1000, 1000);
      final g = l.offset(5).normalized();
      expect(g.width, closeTo(1010, 0.01));
      expect(g.height, closeTo(1010, 0.01));
      // every edge of the grown L is still horizontal or vertical
      final p = g.points;
      for (var i = 0; i < p.length; i++) {
        final a = p[i], b = p[(i + 1) % p.length];
        final dx = (b.x - a.x).abs(), dy = (b.y - a.y).abs();
        expect(min(dx, dy), lessThan(1e-6), reason: 'lado $i torto');
      }
    });

    test('trapézio: cada lado anda exatamente a margem', () {
      const t = MoldOutline([
        Point2D(200, 0),
        Point2D(800, 0),
        Point2D(1000, 600),
        Point2D(0, 600),
      ]);
      final g = t.offset(4);
      // distance from each new edge to the old parallel edge
      final p = t.points, q = g.points;
      for (var i = 0; i < 4; i++) {
        final a = p[i], b = p[(i + 1) % 4];
        final ex = b.x - a.x, ey = b.y - a.y, len = sqrt(ex * ex + ey * ey);
        for (final v in [q[i], q[(i + 1) % 4]]) {
          final d = ((v.x - a.x) * ey - (v.y - a.y) * ex).abs() / len;
          expect(d, closeTo(4, 1e-6));
        }
      }
    });

    test('círculo continua crescendo a margem (sem regressão)', () {
      final c = MoldCatalog.all[0].outline().resized(600, 600);
      expect(c.offset(10).normalized().width, closeTo(620, 0.5));
      expect(c.offset(-10).normalized().width, closeTo(580, 0.5));
    });

    test('ponta muito fina não vira espinho', () {
      const t = MoldOutline([
        Point2D(0, 0),
        Point2D(1000, 50),
        Point2D(0, 100),
      ]);
      final g = t.offset(5).normalized();
      // a miter at this ~6° tip would stick out ~95 mm
      expect(g.width, lessThan(1000 + 4 * 5 + 5 + 1));
    });
  });

  group('esticar um lado', () {
    test('encurtar uma peça oval não cruza o contorno', () {
      final o = MoldCatalog.all[0].outline().resized(700, 250);
      final s = o.stretched(axisX: true, far: true, mm: -100);
      expect(s.width, closeTo(600, 0.5));
      expect(s.height, closeTo(250, 0.5));
      expect(selfIntersects(s), isFalse);
    });

    test('encurtar retângulo denso (contorno da foto) não cruza', () {
      final pts = <Point2D>[
        for (var x = 0; x < 700; x += 5) Point2D(x.toDouble(), 0),
        for (var y = 0; y < 250; y += 5) Point2D(700, y.toDouble()),
        for (var x = 700; x > 0; x -= 5) Point2D(x.toDouble(), 250),
        for (var y = 250; y > 0; y -= 5) Point2D(0, y.toDouble()),
      ];
      final s = MoldOutline(pts).stretched(axisX: true, far: false, mm: -150);
      expect(s.width, closeTo(550, 1e-6));
      expect(selfIntersects(s), isFalse);
      // no edge doubles back on itself either
      final p = s.points;
      for (var i = 0; i < p.length; i++) {
        final a = p[(i - 1 + p.length) % p.length], b = p[i];
        final c = p[(i + 1) % p.length];
        final dot = (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y);
        expect(dot, greaterThanOrEqualTo(-1e-9), reason: 'volta no ponto $i');
      }
    });

    test('alongar segue igual (só a metade do lado anda)', () {
      final o = MoldCatalog.all[0].outline().resized(700, 250);
      final s = o.stretched(axisX: true, far: true, mm: 100);
      expect(s.width, closeTo(800, 0.5));
      expect(selfIntersects(s), isFalse);
    });
  });

  group('furos com margem de corte', () {
    test('margem não arrasta o furo em relação à borda do molde', () {
      const sized = MoldOutline([
        Point2D(0, 0),
        Point2D(700, 0),
        Point2D(700, 250),
        Point2D(0, 250),
      ]);
      // furo a 50 mm da esquerda e 60 mm de cima, Ø 10
      final holes = [(50 / 700, 60 / 250, 10.0)];
      for (final m in [-3.0, 0.0, 3.0]) {
        final r = placeHolesAndMargin(sized, holes, m);
        final h = Hole.fromPolygon(r.holes.single);
        // o vidro cresceu m de cada lado: o furo fica m mais longe da borda
        expect(h.x, closeTo(50 + m, 0.01), reason: 'margem $m');
        expect(h.y, closeTo(60 + m, 0.01), reason: 'margem $m');
        expect(h.diameter, closeTo(10, 0.05));
        // e a volta (arrastar/digitar) devolve a mesma fração
        final f = holeFraction(sized, m, h.x, h.y);
        expect(f.$1, closeTo(50 / 700, 1e-9));
        expect(f.$2, closeTo(60 / 250, 1e-9));
      }
    });
  });

  group('conferência dos furos antes de cortar', () {
    const rect = MoldOutline([
      Point2D(0, 0),
      Point2D(700, 0),
      Point2D(700, 250),
      Point2D(0, 250),
    ]);
    MoldOutline withHoles(List<Hole> hs) =>
        rect.withHoles([for (final h in hs) h.polygon()]);

    test('furo bem colocado: nada a dizer', () {
      final o = withHoles([Hole(100, 100, 6)]);
      expect(holeProblems(o, glassMm: 8), isEmpty);
      expect(holeProblems(rect, glassMm: 8), isEmpty);
    });

    test('furo fora da peça ou cortando a borda', () {
      expect(
        holeProblems(withHoles([Hole(-30, 100, 6)])).single,
        contains('fora da peça'),
      );
      expect(
        holeProblems(withHoles([Hole(4, 100, 6)])).single,
        contains('corta a borda'),
      );
    });

    test('regras do temperado só com a espessura digitada', () {
      // borda do furo a 10 mm da borda do vidro, vidro de 8 mm (pede 16)
      final o = withHoles([Hole(16, 100, 6)]);
      expect(holeProblems(o), isEmpty);
      final p = holeProblems(o, glassMm: 8);
      expect(p.single, contains('10 mm da borda'));
      expect(p.single, contains('16 mm'));
      // furo de Ø 6 em vidro de 10 mm
      final q = holeProblems(withHoles([Hole(100, 100, 3)]), glassMm: 10);
      expect(q.single, contains('menor que a espessura'));
    });

    test('dois furos se encostando ou perto demais', () {
      final touch = withHoles([Hole(100, 100, 6), Hole(110, 100, 6)]);
      expect(holeProblems(touch).single, contains('se encostam'));
      final close = withHoles([Hole(100, 100, 6), Hole(122, 100, 6)]);
      expect(holeProblems(close), isEmpty);
      expect(holeProblems(close, glassMm: 8).single, contains('10 mm um do outro'));
    });

    test('valores inválidos não derrubam a conferência', () {
      final o = rect.withHoles([
        [const Point2D(double.nan, 1), const Point2D(2, 2), const Point2D(3, 1)],
      ]);
      expect(holeProblems(o, glassMm: double.nan).single, contains('inválido'));
    });
  });
}
