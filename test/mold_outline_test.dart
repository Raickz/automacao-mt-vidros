import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/models/board_geometry.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/dxf_writer.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_catalog.dart';
import 'package:mt_vidros_app/features/mold_scan/services/svg_writer.dart';
import 'package:mt_vidros_app/features/mold_scan/services/cut_report_pdf_builder.dart';
import 'package:mt_vidros_app/features/mold_scan/services/quote.dart';

/// Vertices where the outline bends by 5° to 35°: the small kinks a glass
/// edge must not have (below is a smooth curve, above a real corner).
int kinks(MoldOutline o) {
  final p = o.points, n = p.length;
  var count = 0;
  for (var i = 0; i < n; i++) {
    final a = p[(i - 1 + n) % n], b = p[i], c = p[(i + 1) % n];
    final v1x = b.x - a.x, v1y = b.y - a.y, v2x = c.x - b.x, v2y = c.y - b.y;
    final d = sqrt(v1x * v1x + v1y * v1y) * sqrt(v2x * v2x + v2y * v2y);
    if (d == 0) continue;
    final ang = acos(((v1x * v2x + v1y * v2y) / d).clamp(-1.0, 1.0)) * 180 / pi;
    if (ang > 5 && ang < 35) count++;
  }
  return count;
}

void main() {
  test('every catalog shape is a valid closed outline at its default size', () {
    expect(MoldCatalog.all.length, greaterThanOrEqualTo(40));
    final codes = <String>{};
    for (final m in MoldCatalog.all) {
      expect(codes.add(m.code), isTrue, reason: 'duplicate code ${m.code}');
      final o = m.outline();
      expect(o.points.length, greaterThanOrEqualTo(3), reason: m.name);
      expect(o.width, closeTo(m.widthMm, 1e-6), reason: m.name);
      expect(o.height, closeTo(m.heightMm, 1e-6), reason: m.name);
      expect(o.areaMm2, greaterThan(0), reason: m.name);
    }
  });

  test('resize gives exactly the typed width and height', () {
    final o = MoldCatalog.all[1].outline().resized(1234.5, 678.9);
    expect(o.width, closeTo(1234.5, 1e-9));
    expect(o.height, closeTo(678.9, 1e-9));
    expect(o.minX, closeTo(0, 1e-9));
    expect(o.minY, closeTo(0, 1e-9));
  });

  test('rotate swaps width and height; flips keep the size', () {
    final o = MoldCatalog.all[2].outline().resized(400, 900);
    final r = o.rotated90();
    expect(r.width, closeTo(900, 1e-9));
    expect(r.height, closeTo(400, 1e-9));
    expect(o.flippedHorizontally().width, closeTo(400, 1e-9));
    expect(o.flippedVertically().height, closeTo(900, 1e-9));
    expect(
      o.rotated90().rotated90().rotated90().rotated90().width,
      closeTo(400, 1e-9),
    );
  });

  test('offset grows a circle by the margin on each side', () {
    final c = MoldCatalog.all[0].outline().resized(600, 600);
    expect(c.offset(10).normalized().width, closeTo(620, 0.5));
    expect(c.offset(-10).normalized().width, closeTo(580, 0.5));
    expect(c.offset(0).width, closeTo(600, 1e-9));
  });

  test('spline keeps the size within a millimeter and adds points', () {
    final o = MoldCatalog.all
        .firstWhere((m) => m.name.startsWith('Orgânico'))
        .outline();
    final s = o.splined();
    expect(s.points.length, greaterThanOrEqualTo(o.points.length));
    expect(s.width, closeTo(o.width, 1.0));
    expect(s.height, closeTo(o.height, 1.0));
  });

  group('spline (suave) não muda a medida nem estufa os lados', () {
    // Distância de q até o contorno fechado o.
    double dist(MoldOutline o, Point2D q) {
      var best = double.infinity;
      final p = o.points;
      for (var i = 0; i < p.length; i++) {
        final a = p[i], b = p[(i + 1) % p.length];
        final ex = b.x - a.x, ey = b.y - a.y, l2 = ex * ex + ey * ey;
        final t = l2 == 0
            ? 0.0
            : (((q.x - a.x) * ex + (q.y - a.y) * ey) / l2).clamp(0.0, 1.0);
        best = min(best, sqrt(pow(a.x + ex * t - q.x, 2) + pow(a.y + ey * t - q.y, 2)));
      }
      return best;
    }

    test('toda forma da biblioteca fica na medida digitada', () {
      for (final m in MoldCatalog.all) {
        final o = m.outline().resized(1000, 600);
        final s = o.splined();
        // antes: L 1192 x 715, trapézio 1088 x 750, arco 1148 x 661
        expect(s.width, closeTo(1000, 0.01), reason: m.name);
        expect(s.height, closeTo(600, 0.01), reason: m.name);
      }
    });

    test('polígonos (L, trapézio, octógono, estrela) continuam os mesmos', () {
      for (final name in ['Forma em L', 'Trapézio', 'Octógono', 'Estrela']) {
        final o = MoldCatalog.all
            .firstWhere((m) => m.name == name)
            .outline()
            .resized(1000, 600);
        final s = o.splined();
        final worst = s.points.map((q) => dist(o, q)).reduce(max);
        expect(worst, lessThan(0.01), reason: name);
      }
    });

    test('molde da foto com bordas retas: 700 x 250 continua 700 x 250, reto', () {
      final pts = <Point2D>[];
      for (var x = 0.0; x < 700; x += 2) {
        pts.add(Point2D(x, 0));
      }
      for (var y = 0.0; y < 250; y += 2) {
        pts.add(Point2D(700, y));
      }
      for (var x = 700.0; x > 0; x -= 2) {
        pts.add(Point2D(x, 250));
      }
      for (var y = 250.0; y > 0; y -= 2) {
        pts.add(Point2D(0, y));
      }
      final r = MoldOutline(pts).styled(regular: true).resized(700, 250);
      final s = r.splined();
      // antes: 875 x 312,5 mm
      expect(s.width, closeTo(700, 0.01));
      expect(s.height, closeTo(250, 0.01));
      expect(s.points.map((q) => dist(r, q)).reduce(max), lessThan(0.01));
    });

    test('curvas continuam suavizadas (círculo não vira polígono)', () {
      final c = MoldCatalog.all.firstWhere((m) => m.name == 'Círculo').outline().resized(600, 600);
      final s = c.splined();
      // pontos novos entre os originais, todos no círculo de raio 300
      expect(s.points.length, greaterThan(c.points.length));
      for (final q in s.points) {
        expect(sqrt(pow(q.x - 300, 2) + pow(q.y - 300, 2)), closeTo(300, 0.05));
      }
    });
  });

  test('DXF and SVG of a resized mold carry the typed size', () {
    final o = MoldCatalog.all[6].outline().resized(1000, 500);
    final dxf = DxfWriter.write(o.points);
    expect(dxf, contains('SECTION'));
    final svg = SvgWriter.write(o, title: 'a<b');
    expect(svg, contains('width="1000.00mm"'));
    expect(svg, contains('height="500.00mm"'));
    expect(svg, isNot(contains('a<b')));
  });

  test('quote charges the sheet rectangle and the edge length', () {
    final o = MoldCatalog.all[0].outline().resized(1000, 500); // ellipse
    const q = Quote(pricePerM2: 200, pricePerMeter: 10, quantity: 2);
    expect(q.glass(o), closeTo(0.5 * 200 * 2, 1e-9));
    expect(q.edge(o), closeTo(o.perimeterMm / 1000 * 10 * 2, 1e-9));
    expect(Quote.brl(1234.5), 'R\$ 1.234,50');
    expect(Quote.brl(0.07), 'R\$ 0,07');
    expect(Quote.brl(1000000), 'R\$ 1.000.000,00');
    // Auditoria 2026-11-26: valores que antes quebravam a tela ou o texto.
    expect(Quote.brl(-150.5), '-R\$ 150,50');
    expect(Quote.brl(double.infinity), 'R\$ —');
    expect(Quote.brl(1e300), 'R\$ —');
    expect(Quote.unitPrice(1e308), 0, reason: 'preço absurdo não vale');
    expect(Quote.unitPrice(-10), 0);
    expect(Quote.unitPrice(double.nan), 0);
    expect(Quote.unitPrice(null), 0);
    expect(Quote.unitPrice(180), 180);
  });

  test('cut report and label are valid PDFs, accents included', () async {
    final o = MoldCatalog.all[22].outline();
    final job = CutJob(
      name: 'Coração espelho',
      material: 'Espelho prata',
      glassThicknessMm: 4,
      instructions: 'Lapidação reta, furo ø 10',
      marginMm: 2,
      quote: const Quote(pricePerM2: 250, pricePerMeter: 12),
    );
    final report = await CutReportPdfBuilder.report(o, job);
    final label = await CutReportPdfBuilder.label(o, job);
    expect(String.fromCharCodes(report.take(5)), '%PDF-');
    expect(String.fromCharCodes(label.take(5)), '%PDF-');
    expect(report.length, greaterThan(2000));
  });

  test(
    'endireitar: retângulo 700 x 250 colado 1,2° torto volta a 700 x 250',
    () {
      const rect = MoldOutline([
        Point2D(0, 0),
        Point2D(700, 0),
        Point2D(700, 250),
        Point2D(0, 250),
      ]);
      final crooked = rect.rotatedBy(1.2);
      expect(crooked.width, greaterThan(704));
      final a = crooked.straighteningAngle();
      expect(a, closeTo(-1.2, 0.11));
      final s = crooked.rotatedBy(a);
      expect(s.width, closeTo(700, 0.5));
      expect(s.height, closeTo(250, 0.5));
      // a circle has no "straight" orientation
      expect(MoldCatalog.all[0].outline().straighteningAngle(), 0);
    },
  );

  test('distância de fora a fora dos quadrados pretos vira distância entre centros', () {
    final b = BoardGeometry.fromMarkerSpans(
      '197,4',
      '150',
      outerEdgesSquareMm: 180,
    )!;
    expect(b.spanXMm, closeTo(1794, 1e-9));
    expect(b.spanYMm, closeTo(1320, 1e-9));
  });

  group('regularizar (bordas retas e curvas)', () {
    // A 700 x 250 rectangle traced like a photo: 1 mm points, 1.5 mm jogs
    // along the long sides and +-0.6 mm noise.
    List<Point2D> tracedRect() {
      final pts = <Point2D>[];
      var seed = 7;
      double noise() {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        return (seed / 0x7fffffff - 0.5) * 1.2;
      }

      for (var x = 0; x < 700; x++) {
        pts.add(
          Point2D(x.toDouble(), (x > 300 && x < 420 ? 1.5 : 0) + noise()),
        );
      }
      for (var y = 0; y < 250; y++) {
        pts.add(Point2D(700 + noise(), y.toDouble()));
      }
      for (var x = 700; x > 0; x--) {
        pts.add(
          Point2D(
            x.toDouble(),
            250 + (x > 100 && x < 160 ? -1.5 : 0) + noise(),
          ),
        );
      }
      for (var y = 250; y > 0; y--) {
        pts.add(Point2D(noise(), y.toDouble()));
      }
      return pts;
    }

    test('retângulo com degraus e ruído vira 4 cantos retos na medida', () {
      final r = MoldOutline(tracedRect()).regularized();
      expect(r.points.length, 4);
      expect(r.width, closeTo(700, 1.0));
      expect(r.height, closeTo(250, 1.0));
    });

    // Same rectangle with a 200 mm wide, 45 mm tall bump on the long edge
    // (the shadow of a floor joint taken for the piece).
    List<Point2D> rectWithBump({double height = 45, double width = 200}) {
      final pts = <Point2D>[];
      for (var x = 0; x < 1400; x++) {
        final u = (x - 500) / width;
        final bump = u >= 0 && u <= 1 ? height * sin(u * pi) : 0.0;
        pts.add(Point2D(x.toDouble(), -bump));
      }
      for (var y = 0; y < 500; y++) {
        pts.add(Point2D(1400, y.toDouble()));
      }
      for (var x = 1400; x > 0; x--) {
        pts.add(Point2D(x.toDouble(), 500));
      }
      for (var y = 500; y > 0; y--) {
        pts.add(Point2D(0, y.toDouble()));
      }
      return pts;
    }

    test('calombo curto numa borda reta (sombra do piso) é endireitado', () {
      final r = MoldOutline(rectWithBump()).regularized();
      expect(r.points.length, 4);
      expect(r.width, closeTo(1400, 1.0));
      expect(r.height, closeTo(500, 1.0));
    });

    test('bordas quase retas ficam exatamente na horizontal e na vertical', () {
      // The outline the eCutter kept for the shop's test mold (130227),
      // edges 0.4-0.7 degrees off the axes.
      const raw = [
        Point2D(50, 52.77),
        Point2D(53.68, 380.52),
        Point2D(342.75, 382.72),
        Point2D(343.38, 566.53),
        Point2D(621.87, 567.95),
        Point2D(624.99, 763.65),
        Point2D(1723.63, 771.8),
        Point2D(1730.7, 50),
      ];
      final r = MoldOutline(raw).regularized();
      final p = r.points;
      expect(p.length, 8);
      for (var i = 0; i < p.length; i++) {
        final a = p[i], b = p[(i + 1) % p.length];
        expect(
          (a.x - b.x).abs() < 1e-9 || (a.y - b.y).abs() < 1e-9,
          isTrue,
          reason: 'edge $i is slanted: $a -> $b',
        );
      }
      expect(r.width, closeTo(1678, 8)); // size kept to within the average
      expect(r.height, closeTo(721, 8));
    });

    test('borda realmente inclinada (10°) não é endireitada', () {
      const slanted = [
        Point2D(0, 0),
        Point2D(1000, 0),
        Point2D(1000, 500),
        Point2D(0, 500 + 176.3), // a 10 degree slope at the bottom
      ];
      final r = MoldOutline(slanted).squared();
      final a = r.points[2], b = r.points[3];
      expect((a.y - b.y).abs(), greaterThan(100));
    });

    test('parede fora de esquadro (1,2° em 1,5 m) não é endireitada', () {
      // Nicho fora de esquadro: o lado de cima sobe 31 mm em 1500 mm. Antes
      // ele virava horizontal e cada ponta andava ~16 mm sem aviso.
      const niche = [
        Point2D(0, 31.4),
        Point2D(1500, 0),
        Point2D(1500, 800),
        Point2D(0, 800),
      ];
      final r = MoldOutline(niche).squared();
      expect(r.points[0].y, closeTo(31.4, 1e-9));
      expect(r.points[1].y, closeTo(0, 1e-9));
      // Os lados que estão no esquadro continuam endireitados.
      expect(r.points[2].y, r.points[3].y);
      expect(r.points[1].x, r.points[2].x);
    });

    test('borda ondulada por foto ruim: o editor alarga a tolerância sozinho', () {
      // 1500 x 700 with +-7 mm waves (period ~90 mm) on the long edges.
      final pts = <Point2D>[];
      for (var x = 0; x < 1500; x++) {
        pts.add(Point2D(x.toDouble(), 7 * sin(x / 14.0)));
      }
      for (var y = 0; y < 700; y++) {
        pts.add(Point2D(1500, y.toDouble()));
      }
      for (var x = 1500; x > 0; x--) {
        pts.add(Point2D(x.toDouble(), 700 + 7 * sin(x / 14.0)));
      }
      for (var y = 700; y > 0; y--) {
        pts.add(Point2D(0, y.toDouble()));
      }
      final raw = MoldOutline(pts);
      final plain = raw.regularized(); // 5 mm: keeps the waves as curves
      final auto = raw.styled(regular: true);
      expect(plain.wobble, greaterThan(10));
      expect(auto.wobble, lessThan(plain.wobble));
      expect(auto.points.length, lessThan(plain.points.length));
    });

    test('contorno limpo não é mexido pela tolerância automática', () {
      final clean = MoldOutline(rectWithBump(height: 0));
      expect(
        clean.styled(regular: true).points.length,
        clean.regularized().points.length,
      );
    });

    test('entrada para dentro (como um recorte) não é apagada', () {
      final pts = rectWithBump()
          .map((p) => Point2D(p.x, p.y < 0 ? -p.y : p.y))
          .toList();
      // The same 45 mm bump, now going into the piece.
      final r = MoldOutline(pts).regularized();
      expect(r.points.length, greaterThan(4));
    });

    test('saliência grande (mais de 80 mm) continua, pode ser forma de verdade', () {
      final r = MoldOutline(rectWithBump(height: 150)).regularized();
      expect(r.height, greaterThan(600)); // the 150 mm bump is kept
    });

    test('círculo continua curva lisa, sem cantos, na medida', () {
      final c = MoldCatalog.all[0].outline().resized(600, 600).resampled();
      var seed = 3;
      final noisy = MoldOutline([
        for (final p in c.points)
          () {
            seed = (seed * 1103515245 + 12345) & 0x7fffffff;
            final e = (seed / 0x7fffffff - 0.5) * 1.5;
            return Point2D(p.x + e, p.y - e);
          }(),
      ]);
      final r = noisy.regularized();
      expect(r.points.length, greaterThan(40));
      expect(kinks(r), 0, reason: 'curva lisa');
      expect(r.width, closeTo(600, 2));
      expect(r.height, closeTo(600, 2));
    });

    test('peça com um lado curvo mantém os cantos retos e a curva', () {
      // 610 x 500, top edge sagging 60 mm in a smooth arc.
      final pts = <Point2D>[];
      for (var x = 0; x <= 610; x++) {
        pts.add(Point2D(x.toDouble(), 60 * sin(pi * x / 610 / 2)));
      }
      for (var y = 61; y <= 500; y++) {
        pts.add(Point2D(610, y.toDouble()));
      }
      for (var x = 609; x >= 0; x--) {
        pts.add(Point2D(x.toDouble(), 500));
      }
      for (var y = 499; y > 0; y--) {
        pts.add(Point2D(0, y.toDouble()));
      }
      final r = MoldOutline(pts).regularized();
      expect(r.width, closeTo(610, 1.5));
      expect(r.height, closeTo(500, 1.5));
      expect(r.points.length, greaterThan(8), reason: 'a curva continua curva');
      expect(kinks(r), 0, reason: 'sem quebrinhas');
    });
  });

  group('medida inicial do editor (auditoria 2026-11-26)', () {
    // A traced edge: points every mm, each one 0 or 1 mm outside the true
    // line (the pixel steps of the mask), plus a 3 mm burr of fiber on the
    // right edge.
    MoldOutline tracedRect(double w, double h, {bool burr = true}) {
      final rng = Random(7);
      double jag() => rng.nextBool() ? 1.0 : 0.0;
      final pts = <Point2D>[];
      for (var x = 0.0; x < w; x++) {
        pts.add(Point2D(x, -jag()));
      }
      for (var y = 0.0; y < h; y++) {
        final bump = burr && y > 290 && y < 310 ? 3.0 : 0.0;
        pts.add(Point2D(w + max(jag(), bump), y));
      }
      for (var x = w; x > 0; x--) {
        pts.add(Point2D(x, h + jag()));
      }
      for (var y = h; y > 0; y--) {
        pts.add(Point2D(-jag(), y));
      }
      return MoldOutline(pts);
    }

    test(
      'com bordas retas, a medida é a das retas ajustadas, não a dos degraus',
      () {
        final raw = tracedRect(1000, 600);
        // The raw box is set by the outermost steps and the burr.
        expect(raw.width, closeTo(1004, 0.01));
        expect(raw.height, closeTo(602, 0.01));
        final styled = raw.styled(regular: true);
        // The fitted lines run through the middle of the steps (+0,5 mm a
        // side) and ignore the burr. Before the fix the editor stretched this
        // outline back to the raw 1004 x 602 box.
        expect(styled.width, closeTo(1001, 1));
        expect(styled.height, closeTo(601, 0.6));
        expect(styled.points.length, 4, reason: 'retângulo vira 4 cantos');
      },
    );

    test('sem opções, o contorno sai igual', () {
      final raw = tracedRect(400, 300, burr: false);
      expect(identical(raw.styled(), raw), isTrue);
    });
  });
}
