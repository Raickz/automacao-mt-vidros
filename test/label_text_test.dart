import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/cut_report_pdf_builder.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';

MoldOutline rect(double w, double h) => MoldOutline([
  const Point2D(0, 0),
  Point2D(w, 0),
  Point2D(w, h),
  Point2D(0, h),
]);

void main() {
  test('etiqueta mostra a medida com décimo de milímetro, como o relatório', () {
    // Antes: "701 x 250 mm" para uma peça de 700,5 x 250.
    expect(CutReportPdfBuilder.labelSize(rect(700.5, 250)), '700,5 x 250 mm');
    expect(CutReportPdfBuilder.labelSize(rect(1000, 600)), '1000 x 600 mm');
    expect(CutReportPdfBuilder.labelSize(rect(999.96, 600.04)), '1000 x 600 mm');
  });

  test('espessura do vidro laminado não vira número inteiro na etiqueta', () {
    // Antes: 6,38 mm saía "6 mm" e 6,5 saía "7 mm".
    expect(CutReportPdfBuilder.labelMm(6.38), '6,4');
    expect(CutReportPdfBuilder.labelMm(6.5), '6,5');
    expect(CutReportPdfBuilder.labelMm(8), '8');
  });

  test('QR da etiqueta: medida com décimo e "|" digitado não desloca os campos', () {
    final job = CutJob(
      name: 'Box | banheiro',
      order: '12|34',
      material: 'Incolor|8mm',
      date: DateTime(2026, 12, 28, 9, 5, 7),
    );
    final qr = CutReportPdfBuilder.labelQrData(rect(700.5, 250), job);
    expect(
      qr,
      'MT|MT261228-090507|P12/34|Box / banheiro|700,5x250mm|Incolor/8mm',
    );
    expect(qr.split('|'), hasLength(6));
  });
}
