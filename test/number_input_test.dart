import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/models/board_geometry.dart';
import 'package:mt_vidros_app/features/mold_scan/services/camera_pose.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/number_input.dart';

void main() {
  test('preço com milhar brasileiro: "1.200" é mil e duzentos, não 1,2', () {
    // Antes: "1.200" virava 1,2 (orçamento 1000x menor) e "1.200,50" era
    // ignorado (a linha sumia do orçamento).
    expect(parseMoney('1.200'), 1200);
    expect(parseMoney('1.200,50'), 1200.5);
    expect(parseMoney('R\$ 2.350,00'), 2350);
    expect(parseMoney('380'), 380);
    expect(parseMoney('380,5'), 380.5);
    expect(parseMoney('14.5'), 14.5);
    expect(parseMoney('1,200.50'), isNull);
    expect(parseMoney('12.34,5'), isNull);
    expect(parseMoney('NaN'), isNull);
    expect(parseMoney(''), isNull);
    expect(parseQuantity('1.000'), 1000);
    expect(parseQuantity('3,0'), 3);
    expect(parseQuantity('2,5'), isNull);
    expect(parseQuantity('abc'), isNull);
  });

  test('aceita vírgula e ponto, recusa NaN e infinito', () {
    expect(parseDecimal(' 12,5 '), 12.5);
    expect(parseDecimal('4.25'), 4.25);
    expect(parseDecimal(''), isNull);
    expect(parseDecimal('abc'), isNull);
    // double.tryParse aceita estes, e eles passam por qualquer "< mínimo".
    expect(parseDecimal('NaN'), isNull);
    expect(parseDecimal('Infinity'), isNull);
    expect(parseDecimal('-Infinity'), isNull);
    expect(parseDecimal('1e400'), isNull);
  });

  test('distância "NaN" na escala é recusada', () {
    expect(BoardGeometry.fromMarkerSpans('NaN', '120'), isNull);
    expect(BoardGeometry.fromCentimeters('250', 'Infinity'), isNull);
  });

  test('espessura NaN não derruba o desconto de espessura', () {
    const contour = [
      Point2D(100, 100),
      Point2D(600, 100),
      Point2D(600, 400),
      Point2D(100, 400),
    ];
    const pose = CameraPose(nadirMm: Point2D(350, 250), heightMm: 2500);
    expect(
      CameraPoseEstimator.correctForThickness(contour, pose, double.nan),
      contour,
    );
  });
}
