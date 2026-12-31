// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mt_vidros_app/features/mold_scan/models/board_geometry.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_scan_pipeline.dart';

import 'support/synthetic_scene.dart';

final scene = SyntheticScene(
  width: 2400,
  height: 1800,
  boardPixelCorners: const [
    Point2D(190, 360),
    Point2D(2230, 330),
    Point2D(2270, 1500),
    Point2D(150, 1470),
  ],
);

List<Point2D> rect(double x0, double y0, double x1, double y1) => [
  Point2D(x0, y0),
  Point2D(x1, y0),
  Point2D(x1, y1),
  Point2D(x0, y1),
];

Future<MoldScanResult> scan(List<Point2D> mold) => MoldScanPipeline.run(
  scene.renderJpg(SceneConfig(moldPolygonMm: mold, noiseSigma: 3)),
  board: BoardGeometry.standard,
);

bool warnsAboutQr(MoldScanResult r) =>
    r.warnings.any((w) => w.contains('encosta na área do QR'));

void main() {
  const timeout = Timeout(Duration(minutes: 4));

  test(
    'molde com o canto perto do QR: o dente cortado no contorno é avisado',
    () async {
      // Canto superior esquerdo a 75 mm do centro do QR (dentro da área que o
      // app ignora em volta dele, ±117 mm). Antes: contorno com um dente de
      // 43 x 43 mm no canto, mesma caixa externa e nenhum aviso.
      final r = await scan(rect(225, 225, 1200, 800));
      final notch = r.contourMm.where(
        (p) => p.x > 240 && p.x < 280 && p.y > 240 && p.y < 280,
      );
      expect(
        notch,
        isNotEmpty,
        reason: 'o dente existe (a área do QR é ignorada)',
      );
      expect(warnsAboutQr(r), isTrue, reason: r.warnings.join('\n'));
      expect(
        r.warnings.firstWhere((w) => w.contains('encosta na área do QR')),
        contains('superior esquerdo'),
      );

      // A prévia mostra as áreas ignoradas: branco em volta dos QR, vermelho
      // na que o molde invadiu. Quadro de 2500 mm em 1000 px: 0,4 px/mm.
      final preview = img.decodeJpg(r.previewPng!)!;
      bool near(int x, int y, bool Function(img.Pixel) ok) => [
        for (var dx = -2; dx <= 2; dx++) preview.getPixel(x + dx, y),
      ].any(ok);
      bool red(img.Pixel p) => p.r > 190 && p.g < 90 && p.b < 90;
      bool white(img.Pixel p) => p.r > 215 && p.g > 215 && p.b > 215;
      // Lado direito da área do QR superior esquerdo (150 + 117 mm), na
      // altura do centro do QR (150 mm), fora do molde.
      expect(near(107, 60, red), isTrue, reason: 'área invadida em vermelho');
      // Lado esquerdo da área do QR superior direito (2350 - 117 mm).
      expect(near(893, 60, white), isTrue, reason: 'área livre em branco');
      expect(near(893, 60, red), isFalse);
    },
    timeout: timeout,
  );

  test(
    'molde encostando no QR do canto inferior direito: o canto certo é citado',
    () async {
      final r = await scan(rect(1300, 700, 2260, 1260));
      final w = r.warnings.firstWhere(
        (w) => w.contains('encosta na área do QR'),
        orElse: () => '',
      );
      expect(w, contains('inferior direito'), reason: r.warnings.join('\n'));
    },
    timeout: timeout,
  );

  test('molde afastado dos QR: sem aviso', () async {
    final r = await scan(rect(300, 300, 1200, 800));
    expect(warnsAboutQr(r), isFalse, reason: r.warnings.join('\n'));
    final b = boundingBox(r.contourMm);
    expect(b.width, closeTo(900, 2.5));
    expect(b.height, closeTo(500, 2.5));
  }, timeout: timeout);
}
