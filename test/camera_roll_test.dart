// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/models/board_geometry.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_scan_pipeline.dart';

import 'support/synthetic_scene.dart';

/// The board lying on the floor is often photographed from its other side
/// (upside down in the photo) or with the phone held upright (board turned a
/// quarter in the photo). The QR say which corner is which, so the
/// measurement must come out the same, in the board's own orientation.
void main() {
  const timeout = Timeout(Duration(minutes: 4));
  const trapezoid = [
    Point2D(1000, 500),
    Point2D(1700, 520),
    Point2D(1800, 900),
    Point2D(1400, 1000),
    Point2D(1000, 900),
  ];

  Future<void> check(SyntheticScene s) async {
    final bytes = s.renderJpg(
      const SceneConfig(moldPolygonMm: trapezoid, noiseSigma: 3),
    );
    final r = await MoldScanPipeline.run(bytes, board: BoardGeometry.standard);
    final got = boundingBox(r.contourMm), want = boundingBox(trapezoid);
    print(
      '  medido ${got.width.toStringAsFixed(1)} x ${got.height.toStringAsFixed(1)} '
      'em ${got.minX.toStringAsFixed(1)},${got.minY.toStringAsFixed(1)}',
    );
    expect(got.width, closeTo(want.width, 2.5));
    expect(got.height, closeTo(want.height, 2.5));
    expect(got.minX, closeTo(want.minX, 2.5));
    expect(got.minY, closeTo(want.minY, 2.5));
  }

  test(
    'quadro de cabeça para baixo na foto (fotografado do outro lado)',
    () async {
      await check(
        SyntheticScene(
          width: 2400,
          height: 1800,
          boardPixelCorners: const [
            Point2D(2270, 1500),
            Point2D(150, 1470),
            Point2D(190, 360),
            Point2D(2230, 330),
          ],
        ),
      );
    },
    timeout: timeout,
  );

  test('celular em pé: quadro girado 90 graus na foto', () async {
    await check(
      SyntheticScene(
        width: 1800,
        height: 2400,
        boardPixelCorners: const [
          Point2D(1470, 190),
          Point2D(1500, 2270),
          Point2D(330, 2230),
          Point2D(360, 150),
        ],
      ),
    );
  }, timeout: timeout);
}
