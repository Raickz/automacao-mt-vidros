import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/cut_job.dart';
import 'package:mt_vidros_app/features/mold_scan/services/dxf_writer.dart';
import 'package:mt_vidros_app/features/mold_scan/services/hole_detector.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_writer.dart';

List<String> codes(String dxf) =>
    dxf.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

List<double> valuesOf(String dxf, String code) {
  final lines = codes(dxf);
  return [
    for (var i = 0; i < lines.length - 1; i++)
      if (lines[i] == code) double.parse(lines[i + 1]),
  ];
}

void main() {
  test(
    'gera um LINE por segmento, fechando o contorno, com os vértices corretos',
    () {
      final square = [
        const Point2D(0, 0),
        const Point2D(100, 0),
        const Point2D(100, 100),
        const Point2D(0, 100),
      ];

      final dxf = DxfWriter.write(square);

      expect(dxf, contains('SECTION'));
      expect(dxf, contains('ENTITIES'));
      expect(dxf, isNot(contains('LWPOLYLINE')));
      expect(codes(dxf).where((l) => l == 'LINE').length, 4);
      expect(dxf, contains('ENDSEC'));
      expect(dxf, contains('EOF'));

      // 10/20 = start of each segment.
      expect(valuesOf(dxf, '10'), [0.0, 100.0, 100.0, 0.0]);
      // Image Y grows downward; DXF is Y-up, so the shape is flipped.
      expect(valuesOf(dxf, '20'), [100.0, 100.0, 0.0, 0.0]);

      // 11/21 = end of each segment. The last one ends where the first starts.
      expect(valuesOf(dxf, '11').last, valuesOf(dxf, '10').first);
      expect(valuesOf(dxf, '21').last, valuesOf(dxf, '20').first);
    },
  );

  test(
    'inverte o eixo Y e leva o contorno para a origem (sem espelhar a peça)',
    () {
      // Notch on the TOP of the photo (small y) must end up at the TOP in DXF
      // (large y), far from the board's origin offset.
      final shape = [
        const Point2D(1000, 500),
        const Point2D(1100, 500),
        const Point2D(1100, 540), // top notch lowers the right-top corner
        const Point2D(1200, 540),
        const Point2D(1200, 700),
        const Point2D(1000, 700),
      ];
      final dxf = DxfWriter.write(shape);
      final xs = valuesOf(dxf, '10'), ys = valuesOf(dxf, '20');
      expect(xs.reduce((a, b) => a < b ? a : b), 0.0);
      expect(ys.reduce((a, b) => a < b ? a : b), 0.0);
      expect(ys.first, 200.0); // photo top (y=500) -> DXF top
      expect(ys[2], 160.0); // notch is below the top edge in DXF as well
      expect(dxf, contains(r'$INSUNITS'));
    },
  );

  test(
    'escreve material, espessura e instruções como comentários ASCII (999)',
    () {
      final dxf = DxfWriter.write(
        const [Point2D(0, 0), Point2D(10, 0), Point2D(0, 10)],
        comments: [
          'Projeto: Porta cozinha',
          'Instruções de corte: fresa 6 mm\ncuidado nas quinas — ok',
        ],
      );
      final lines = codes(dxf);
      final comments = [
        for (var i = 0; i < lines.length - 1; i++)
          if (lines[i] == '999') lines[i + 1],
      ];
      expect(comments, [
        'Projeto: Porta cozinha',
        'Instrucoes de corte: fresa 6 mm',
        'cuidado nas quinas ? ok',
      ]);
      expect(dxf.codeUnits.every((c) => c < 128), isTrue);
      // Comments come before the first section, so readers skip them.
      expect(dxf.indexOf('999'), lessThan(dxf.indexOf('SECTION')));
    },
  );

  test('o nome do arquivo leva nome, material e espessura', () {
    expect(
      DxfWriter.fileName(name: 'Molde 01', material: 'Vidro', thicknessMm: 4),
      'Molde_01_vidro_4mm.dxf',
    );
    expect(
      DxfWriter.fileName(
        name: 'Porta é/ção',
        material: ' espelho ',
        thicknessMm: 3.5,
      ),
      'Porta_e_cao_espelho_3.5mm.dxf',
    );
    expect(
      DxfWriter.fileName(name: '  ', material: '', thicknessMm: null),
      'molde.dxf',
    );
  });

  test('rejeita contornos com menos de 3 pontos', () {
    final tooFew = [const Point2D(0, 0), const Point2D(10, 10)];
    expect(() => DxfWriter.write(tooFew), throwsArgumentError);
  });

  test('rejeita coordenada NaN ou infinita em vez de gravar DXF quebrado', () {
    expect(
      () => DxfWriter.write([
        const Point2D(0, 0),
        const Point2D(double.nan, 0),
        const Point2D(0, 10),
      ]),
      throwsArgumentError,
    );
    expect(
      () => DxfWriter.write([
        const Point2D(0, 0),
        const Point2D(double.infinity, 0),
        const Point2D(0, 10),
      ]),
      throwsArgumentError,
    );
  });

  test('comentário hostil não quebra o formato DXF', () {
    final dxf = DxfWriter.write(
      [const Point2D(0, 0), const Point2D(10, 0), const Point2D(0, 10)],
      comments: ['Projeto: x\r\n0\nEOF\u0000\u001b[31m'],
    );
    final lines = dxf.split('\n');
    // Every 999 value is followed by a group code; EOF only at the very end.
    expect(lines.where((l) => l.trim() == 'EOF').length, 1);
    expect(
      dxf.codeUnits.every((c) => c == 0x0A || (c >= 32 && c < 127)),
      isTrue,
    );
  });

  test('nome de arquivo sem caminho, sem controle e com tamanho limitado', () {
    final name = DxfWriter.fileName(
      name: '../../etc/passwd\u0000 Área ${'x' * 500}',
      material: 'C:\\Windows\\vidro',
    );
    expect(name, isNot(contains('/')));
    expect(name, isNot(contains('\\')));
    expect(name, isNot(contains('..')));
    expect(name, isNot(contains(':')));
    expect(name.length, lessThanOrEqualTo(60 + 1 + 30 + 4));
    expect(name, startsWith('etc_passwd_Area_x'));
    expect(DxfWriter.safeFileBase('Área de serviço'), 'Area_de_servico');
    expect(DxfWriter.safeFileBase('...'), '');
  });

  test('pedido: retângulo com folga de 10 cm e origem no canto dele', () {
    expect(CutJob.orderRect(1430, 1980.2, CutJob.defaultSlackMm), (1530, 2081));
    expect(CutJob.orderRect(1430, 1980, 100), (1530, 2080));
    final dxf = DxfWriter.write(const [
      Point2D(10, 10),
      Point2D(110, 10),
      Point2D(110, 60),
    ], padMm: 50);
    final xs = RegExp(r'\n10\n([\d.]+)')
        .allMatches(dxf)
        .map((m) => double.parse(m[1]!));
    final ys = RegExp(r'\n20\n([\d.]+)')
        .allMatches(dxf)
        .map((m) => double.parse(m[1]!));
    expect(xs.reduce((a, b) => a < b ? a : b), 50);
    expect(ys.reduce((a, b) => a < b ? a : b), 50);
    expect(
      DxfWriter.fileName(name: 'Espelho', order: '130918', thicknessMm: 4),
      'Pedido130918_Espelho_4mm.dxf',
    );
  });

  test(
    'furo inválido (vazio, NaN, raio zero) é recusado ao escrever DXF e SAG',
    () {
      const sq = [
        Point2D(0, 0),
        Point2D(100, 0),
        Point2D(100, 100),
        Point2D(0, 100),
      ];
      final bad = <List<Point2D>>[
        const [],
        const [Point2D(50, 50), Point2D(51, 50)],
        const [Point2D(double.nan, 50), Point2D(60, 50), Point2D(55, 60)],
        const [Point2D(50, 50), Point2D(50, 50), Point2D(50, 50)],
      ];
      for (final ring in bad) {
        expect(() => DxfWriter.write(sq, holes: [ring]), throwsArgumentError);
        expect(
          () => SagWriter.write(
            sq,
            rectWidth: 200,
            rectHeight: 200,
            holes: [ring],
          ),
          throwsArgumentError,
        );
      }
      // A real hole still goes through.
      final ok = Hole(50, 50, 10).polygon();
      expect(DxfWriter.write(sq, holes: [ok]), contains('CIRCLE'));
      expect(
        SagWriter.write(sq, rectWidth: 200, rectHeight: 200, holes: [ok]),
        contains('G3'),
      );
    },
  );
}
