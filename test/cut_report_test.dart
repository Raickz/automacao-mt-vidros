import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/cut_report_pdf_builder.dart';
import 'package:mt_vidros_app/features/mold_scan/services/hole_detector.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/services/quote.dart';
import 'package:mt_vidros_app/features/mold_scan/services/svg_writer.dart';

/// Texto desenhado no PDF (fonte embutida: o texto vai literal nos fluxos
/// comprimidos) e número de páginas.
({String text, int pages}) readPdf(Uint8List pdf) {
  final raw = latin1.decode(pdf);
  final out = StringBuffer();
  final re = RegExp(r'stream\r?\n');
  var from = 0;
  while (true) {
    final m = re.firstMatch(raw.substring(from));
    if (m == null) break;
    final start = from + m.end;
    final end = raw.indexOf('endstream', start);
    try {
      out.write(latin1.decode(ZLibDecoder().convert(pdf.sublist(start, end))));
    } catch (_) {}
    from = end + 9;
  }
  final pages = RegExp(r'/Type\s*/Page[^s]').allMatches(raw).length;
  // Cada palavra é desenhada à parte: "[(Furo)]TJ ... [(1)]TJ".
  final words = RegExp(r'\[\((.*?)\)\]TJ')
      .allMatches(out.toString())
      .map((m) => m.group(1));
  return (text: words.join(' '), pages: pages);
}

const piece = MoldOutline([
  Point2D(0, 0),
  Point2D(1000, 0),
  Point2D(1000, 600),
  Point2D(0, 600),
]);

void main() {
  final withHole = piece.withHoles([const Hole(250, 300, 17.5).polygon()]);

  test('SVG leva os furos como no DXF (antes saía só o contorno)', () {
    final svg = SvgWriter.write(withHole, title: 'Tampo');
    expect(svg, contains('<circle cx="250.00" cy="300.00" r="17.50"'));
    expect(SvgWriter.write(piece), isNot(contains('<circle')));
    expect(
      () => SvgWriter.write(
        piece.withHoles([
          [Point2D(double.nan, 0), Point2D(1, 0), Point2D(0, 1)],
        ]),
      ),
      throwsArgumentError,
    );
  });

  test('relatório lista os furos e desconta a área deles', () async {
    final pdf = await CutReportPdfBuilder.report(
      withHole,
      CutJob(name: 'Tampo'),
    );
    final text = readPdf(pdf).text;
    expect(text, contains('Furo 1'));
    expect(text, contains('D 35,0 mm, centro a 250,0 mm da esquerda'));
    // 0,600 m² - furo de Ø 35 (0,00096 m²).
    expect(text, contains('0,599 m'));
  });

  test(
    'instruções longas não somem com o orçamento: vão para outra página',
    () async {
      final job = CutJob(
        name: 'Box',
        instructions: [
          for (var i = 1; i <= 60; i++) 'Linha $i das instrucoes de corte',
        ].join('\n'),
        quote: const Quote(pricePerM2: 380, quantity: 2),
      );
      final r = readPdf(await CutReportPdfBuilder.report(piece, job));
      // Antes: página única; a partir de ~14 linhas o "Orçamento" e o Total
      // sumiam sem erro, e com 40 linhas até as instruções.
      expect(r.pages, greaterThan(1));
      expect(r.text, contains('Linha 60 das'));
      expect(r.text, contains('Total'));
      expect(r.text, contains('Medidas a conferir na trena'));
    },
  );

  test(
    'instrução numa linha só, muito longa, também não trava nem some',
    () async {
      final job = CutJob(
        name: 'Box',
        instructions: List.filled(900, 'lapidar').join(' '),
        quote: const Quote(pricePerM2: 380),
      );
      final r = readPdf(await CutReportPdfBuilder.report(piece, job));
      expect(r.text, contains('Total'));
    },
  );
}
