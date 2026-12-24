// ignore_for_file: avoid_print
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/models/board_geometry.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_scan_pipeline.dart';

import 'support/synthetic_scene.dart';

/// Where the edge of the piece is placed. A blurred step edge is at half the
/// contrast between piece and board; the edge used to be placed at 35%, so
/// the half-covered pixels stayed in and every piece came out ~0.4 mm larger
/// per side (a 600 mm circle measured 601, a 1000 x 600 rectangle with
/// straight edges 1000,6 x 600,6).
void main() {
  const timeout = Timeout(Duration(minutes: 4));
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

  Future<MoldOutline> scan(SceneConfig cfg) async {
    final r = await MoldScanPipeline.run(
      scene.renderJpg(cfg),
      board: BoardGeometry.standard,
    );
    return MoldOutline(r.contourMm);
  }

  test('círculo de 600 mm: diâmetro pela área fica a 0,4 mm do real', () async {
    final circle = [
      for (var i = 0; i < 720; i++)
        Point2D(1250 + 300 * cos(i * pi / 360), 750 + 300 * sin(i * pi / 360)),
    ];
    final o = await scan(SceneConfig(moldPolygonMm: circle, noiseSigma: 3));
    final d = 2 * sqrt(o.areaMm2 / pi);
    print('  diâmetro pela área ${d.toStringAsFixed(2)} mm (real 600)');
    expect(d, closeTo(600, 0.4));
  }, timeout: timeout);

  test('retângulo 1000 x 600 torto 3°: retas ajustadas a 0,4 mm do real', () async {
    final rect = MoldOutline(const [
      Point2D(0, 0),
      Point2D(1000, 0),
      Point2D(1000, 600),
      Point2D(0, 600),
    ]).rotatedBy(3 * pi / 180).normalized();
    final placed = [for (final p in rect.points) Point2D(p.x + 700, p.y + 420)];
    final o = (await scan(SceneConfig(moldPolygonMm: placed, noiseSigma: 3)))
        .styled(regular: true);
    final s = o.rotatedBy(o.straighteningAngle());
    print(
      '  retas ${s.width.toStringAsFixed(2)} x ${s.height.toStringAsFixed(2)}',
    );
    expect(s.width, closeTo(1000, 0.4));
    expect(s.height, closeTo(600, 0.4));
  }, timeout: timeout);

  test('molde com a beira clara (pouco contraste): a beira não é mordida', () async {
    const rect = [
      Point2D(750, 450),
      Point2D(1750, 450),
      Point2D(1750, 1050),
      Point2D(750, 1050),
    ];
    // A 12 mm strip along the right edge with ~45% of the piece's contrast.
    final o = await scan(
      const SceneConfig(
        moldPolygonMm: rect,
        noiseSigma: 3,
        grooves: [(Point2D(1750, 440), Point2D(1750, 1060), 24.0)],
        grooveColor: (88, 106, 146),
      ),
    );
    final s = o.styled(regular: true);
    print(
      '  beira clara: ${s.minX.toStringAsFixed(2)}..${s.maxX.toStringAsFixed(2)} (real 750..1750)',
    );
    // The pale side ends ~0,7 mm short (the same before and after the edge
    // moved to half the contrast: the outer layer compares with the pale
    // strip itself, not with the rest of the piece); the normal side is
    // within 0,3 mm (it was 0,4 mm out before).
    expect(s.maxX, closeTo(1750, 0.8), reason: 'lado da beira clara');
    expect(s.minX, closeTo(750, 0.3));
  }, timeout: timeout);
}
