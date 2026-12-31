import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mt_vidros_app/features/mold_scan/services/background_model.dart';
import 'package:mt_vidros_app/features/mold_scan/services/contour_extractor.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/polyline_simplifier.dart';

/// Molde com rasgo ou entalhe (recorte de dobradiça, fechadura) colado girado
/// no quadro. O preenchimento de "vãos cercados" olhava só para os 4 eixos
/// (esquerda, direita, cima, baixo): um rasgo de 60 mm girado 30-45° tem
/// parede nos 4 eixos e era quase todo preenchido — o vidro saía sem o
/// recorte, com a mesma largura × altura, sem nenhum aviso.

double area(List<Point2D> p) {
  var a = 0.0;
  for (var i = 0; i < p.length; i++) {
    final q = p[i], r = p[(i + 1) % p.length];
    a += q.x * r.y - r.x * q.y;
  }
  return a.abs() / 2;
}

bool inside(List<Point2D> poly, double x, double y) {
  var c = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.y > y) != (b.y > y) &&
        x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x) {
      c = !c;
    }
  }
  return c;
}

/// Foto retificada a 1 px/mm: molde vermelho no azul do quadro, borda
/// suavizada (4 x 4 amostras por pixel) como numa foto de verdade.
img.Image render(List<Point2D> poly, int w, int h) {
  final image = img.Image(width: w, height: h, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(20, 90, 200));
  final xs = poly.map((p) => p.x), ys = poly.map((p) => p.y);
  final x0 = xs.reduce(min).floor() - 1, x1 = xs.reduce(max).ceil() + 1;
  final y0 = ys.reduce(min).floor() - 1, y1 = ys.reduce(max).ceil() + 1;
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      var n = 0;
      for (var sy = 0; sy < 4; sy++) {
        for (var sx = 0; sx < 4; sx++) {
          if (inside(poly, x + (sx + 0.5) / 4, y + (sy + 0.5) / 4)) n++;
        }
      }
      if (n == 0) continue;
      final f = n / 16;
      image.setPixelRgb(
        x,
        y,
        (20 + (200 - 20) * f).round(),
        (90 + (30 - 90) * f).round(),
        (200 + (30 - 200) * f).round(),
      );
    }
  }
  return image;
}

List<Point2D> rotated(List<Point2D> p, double deg, Point2D c) {
  final a = deg * pi / 180, cs = cos(a), sn = sin(a);
  return [
    for (final q in p)
      Point2D(
        c.x + (q.x - c.x) * cs - (q.y - c.y) * sn,
        c.y + (q.x - c.x) * sn + (q.y - c.y) * cs,
      ),
  ];
}

void main() {
  const w = 1500, h = 1200;
  const c = Point2D(750, 600);

  double measuredArea(List<Point2D> mold) {
    final r = ContourExtractor.extract(
      image: render(mold, w, h),
      background: BackgroundModel.constant(20, 90, 200),
      pixelsPerMm: 1,
      ignoreBorderMm: 50,
    );
    return area(PolylineSimplifier.simplify(r.contourMm, 0.8));
  }

  // Retângulo 800 x 400 com um rasgo de [slotW] x 200 mm no meio do lado de cima.
  List<Point2D> slotted(double slotW) => [
    const Point2D(350, 400),
    Point2D(750 - slotW / 2, 400),
    Point2D(750 - slotW / 2, 600),
    Point2D(750 + slotW / 2, 600),
    Point2D(750 + slotW / 2, 400),
    const Point2D(1150, 400),
    const Point2D(1150, 800),
    const Point2D(350, 800),
  ];

  for (final slotW in [40.0, 60.0]) {
    for (final deg in [0.0, 20.0, 30.0, 45.0]) {
      test('rasgo de ${slotW.round()} mm com o molde girado $deg°: o rasgo '
          'não é preenchido', () {
        final mold = rotated(slotted(slotW), deg, c);
        final got = measuredArea(mold), want = area(mold);
        // Antes: +8 700 mm² a 30° e +9 400 mm² a 45° (rasgo de 60 mm de
        // 12 000 mm² quase todo fechado). Borda de ~2,8 m: ±1 500 mm² é
        // ~0,5 mm de borda.
        expect(
          got - want,
          inInclusiveRange(-1500, 1500),
          reason:
              'área medida ${got.round()} mm², real ${want.round()} mm² '
              '(rasgo ${(slotW * 200).round()} mm²)',
        );
      });
    }
  }

  test(
    'entalhe em V (60 mm de boca, 150 de fundo) girado 30° não é fechado',
    () {
      final mold = rotated(
        const [
          Point2D(350, 400),
          Point2D(720, 400),
          Point2D(750, 550),
          Point2D(780, 400),
          Point2D(1150, 400),
          Point2D(1150, 800),
          Point2D(350, 800),
        ],
        30,
        c,
      );
      final got = measuredArea(mold), want = area(mold);
      // O V tem 4 500 mm²; o fechamento (raio 8 mm) arredonda só a ponta.
      expect(got - want, inInclusiveRange(-1500, 1500));
    },
  );
}
