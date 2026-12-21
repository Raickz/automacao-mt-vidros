import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/dxf_writer.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_reader.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_writer.dart';
import 'package:mt_vidros_app/features/queue/table_job.dart';

void main() {
  const job = TableJob(
    seller: 'Maria',
    order: ' 130918 ',
    client: ' João da Silva ',
    reference: 'espelho do banheiro',
    material: 'espelho',
    thicknessMm: 4,
    widthMm: 1430,
    heightMm: 1980.2,
    slackMm: 100,
    dxf: '0\nEOF\n',
    sag: '  1.000 1.000\r\n',
    shapeCode: '6A3F1C20',
  );

  test('pedido e cliente são obrigatórios para enviar', () {
    expect(TableJob.missing(order: '', client: 'João'), isNotNull);
    expect(TableJob.missing(order: '130918', client: '  '), isNotNull);
    expect(TableJob.missing(order: '130918', client: 'João'), isNull);
  });

  test('linha enviada ao banco: retângulo com folga e textos aparados', () {
    final r = job.toRow(photoPath: 'u/1.png');
    expect(r['pedido'], '130918');
    expect(r['cliente'], 'João da Silva');
    expect(r['vendedor'], 'Maria');
    expect(r['ret_largura_mm'], 1530);
    expect(r['ret_altura_mm'], 2081);
    expect(r['folga_mm'], 100);
    expect(r['foto_path'], 'u/1.png');
    expect(r['dxf'], '0\nEOF\n');
    expect(r['sag'], '  1.000 1.000\r\n');
    expect(r['codigo_forma'], '6A3F1C20');
  });

  test('código da forma repetido na fila é apontado (dois celulares no mesmo segundo)', () {
    QueuedMold mold(String id, String? code) => QueuedMold.fromJson({
      'id': id,
      'criado_em': '2026-12-03T10:00:00+00:00',
      'largura_mm': 500,
      'altura_mm': 300,
      'ret_largura_mm': 600,
      'ret_altura_mm': 400,
      'codigo_forma': code,
    })!;
    final list = [
      mold('a', '6A3F1C20'),
      mold('b', '6A3F1C21'),
      mold('c', '6A3F1C20'),
      mold('d', null),
      mold('e', null),
    ];
    expect(QueuedMold.repeatedCodes(list), {'6A3F1C20'});
    expect(QueuedMold.repeatedCodes(list.sublist(0, 2)), isEmpty);
  });

  test('lê a linha devolvida pelo banco e recusa a incompleta', () {
    final m = QueuedMold.fromJson({
      'id': 'abc',
      'criado_em': '2026-11-28T15:30:00+00:00',
      'vendedor': 'Maria',
      'pedido': '130918',
      'cliente': 'João da Silva',
      'referencia': '',
      'material': 'espelho',
      'espessura_mm': 4,
      'largura_mm': 1430,
      'altura_mm': 1980.2,
      'ret_largura_mm': 1530,
      'ret_altura_mm': 2081,
      'foto_path': null,
      'status': 'aguardando',
    })!;
    expect(m.status, MoldStatus.waiting);
    expect(m.rectWidth, 1530);
    expect(m.thicknessMm, 4);
    expect(m.fileName, 'Pedido130918_Joao_da_Silva_1430x1980mm.dxf');
    expect(QueuedMold.fromJson({'id': 'x'}), isNull);
    expect(QueuedMold.fromJson('lixo'), isNull);
    expect(MoldStatus.parse('cortado'), MoldStatus.cut);
    expect(MoldStatus.parse('???'), MoldStatus.waiting);
  });

  QueuedMold row({
    Object? photo,
    double w = 700,
    double h = 250,
    Object? code = '6A3F1C20',
  }) => QueuedMold.fromJson({
    'id': 'abc',
    'criado_em': '2026-11-28T15:30:00+00:00',
    'largura_mm': w,
    'altura_mm': h,
    'ret_largura_mm': w + 100,
    'ret_altura_mm': h + 100,
    'foto_path': photo,
    'codigo_forma': code,
  })!;

  test('caminho da foto vindo da fila: só o formato que o app grava', () {
    const ok = '3f2a9c1e-0b7d-4c55-9e3a-1d2b3c4d5e6f/1764340200000.png';
    expect(row(photo: ok).photoPath, ok);
    for (final bad in [
      '../../../rest/v1/moldes?select=*',
      'u/../../x.png',
      'u/1.png?x=1',
      '/abs/1.png',
      'u/1.jpg',
      'u%2F..%2F/1.png',
      '',
      42,
    ]) {
      expect(row(photo: bad).photoPath, isNull, reason: '$bad');
    }
  });

  test('código da forma vindo da fila: só 8 hexadecimais maiúsculos', () {
    expect(row().shapeCode, '6A3F1C20');
    expect(row().sagFileName, '6A3F1C20.sag');
    for (final bad in [
      '../../x',
      '6a3f1c20', // lower case: never made by the app
      '6A3F1C2',
      '6A3F1C200',
      'GGGGGGGG',
      '6A3F1C20.sag',
      '',
      7,
      null,
    ]) {
      expect(row(code: bad).shapeCode, isNull, reason: '$bad');
      expect(row(code: bad).sagFileName, isNull);
    }
  });

  group('SAG baixado da fila é conferido antes de ir para a mesa', () {
    final shape = [
      const Point2D(0, 0),
      const Point2D(700, 0),
      const Point2D(700, 250),
      const Point2D(0, 250),
    ];
    final sag = SagWriter.write(
      shape,
      rectWidth: 800,
      rectHeight: 350,
      padMm: 50,
    );

    test('SAG do próprio app, com as medidas da fila: passa', () {
      expect(row().sagProblem(sag), isNull);
      expect(row().sagProblem(sag.replaceAll('\r\n', '\n')), isNull);
    });

    test('arquivo gigante: recusado antes de ler', () {
      final huge = '$sag${' ' * QueuedMold.maxFileChars}';
      expect(row().sagProblem(huge), contains('grande demais'));
    });

    test('medida ou retângulo diferente da fila: avisa', () {
      expect(row(w: 702).sagProblem(sag), contains('700'));
      expect(row(h: 252.5).sagProblem(sag), isNotNull);
      expect(row(w: 700.9).sagProblem(sag), isNull);
      final other = SagWriter.write(shape, rectWidth: 900, rectHeight: 350);
      expect(row().sagProblem(other), contains('retângulo'));
    });

    test('arquivo cortado, vazio ou que não é SAG: avisa', () {
      for (final bad in [
        sag.substring(0, sag.length ~/ 2),
        '',
        'qualquer coisa',
        sag.replaceAll('G1X', 'G9X'),
      ]) {
        expect(row().sagProblem(bad), isNotNull, reason: bad);
      }
    });

    test('SAG com números absurdos não trava a tela nem passa', () {
      // Arco de raio 1e300: antes o laço de pontos não terminava (o
      // navegador congelava a fila da mesa).
      final hostile = sag.replaceFirst(
        RegExp(r'G1X[^\r\n]*'),
        'G2X0.000Y0.000I0.000J0.000R${'9' * 300}',
      );
      final watch = Stopwatch()..start();
      expect(row().sagProblem(hostile), isNotNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      // Infinito ou NaN no retângulo ou nos pontos: comparações com NaN
      // davam "falso" e o SAG passava como bom.
      final lines = sag.split('\r\n');
      expect(
        row().sagProblem(['NaN NaN', ...lines.skip(1)].join('\r\n')),
        isNotNull,
      );
      final allInf = sag.replaceAllMapped(
        RegExp(r'(G1?)X[-\d.]+Y[-\d.]+'),
        (m) => '${m[1]}X${'9' * 400}Y${'9' * 400}',
      );
      expect(row().sagProblem(allInf), isNotNull);
    });

    test('SAG com arcos (molde redondo) também passa', () {
      final circle = [
        for (var k = 0; k < 600; k++)
          Point2D(
            300 + 300 * cos(2 * pi * k / 600),
            300 + 300 * sin(2 * pi * k / 600),
          ),
      ];
      final s = SagWriter.write(
        circle,
        rectWidth: 700,
        rectHeight: 700,
        padMm: 50,
      );
      expect(row(w: 600, h: 600).sagProblem(s), isNull);
    });

    test('arco com raio que não bate com o centro: avisa', () {
      final circle = [
        for (var k = 0; k < 600; k++)
          Point2D(
            300 + 300 * cos(2 * pi * k / 600),
            300 + 300 * sin(2 * pi * k / 600),
          ),
      ];
      final s = SagWriter.write(
        circle,
        rectWidth: 700,
        rectHeight: 700,
        padMm: 50,
      );
      expect(SagReader.parse(s)!.arcsConsistent(), isTrue);
      final bad = s.replaceFirstMapped(
        RegExp(r'(G[23]X[^\r\n]*R)([\d.]+)'),
        (m) => '${m[1]}${(double.parse(m[2]!) + 5).toStringAsFixed(3)}',
      );
      expect(bad, isNot(s));
      expect(row(w: 600, h: 600).sagProblem(bad), contains('raio'));
    });
  });

  group('DXF baixado da fila é conferido antes de ir para a mesa', () {
    final rect = [
      const Point2D(0, 0),
      const Point2D(700, 0),
      const Point2D(700, 250),
      const Point2D(0, 250),
    ];
    final dxf = DxfWriter.write(rect, padMm: 50, comments: ['Cliente: Joao']);

    test('DXF do próprio app, com a medida da fila: passa', () {
      final size = DxfWriter.lineExtents(dxf)!;
      expect(size.$1, closeTo(700, 1e-9));
      expect(size.$2, closeTo(250, 1e-9));
      expect(row().dxfProblem(dxf), isNull);
      expect(row().dxfProblem(dxf.replaceAll('\n', '\r\n')), isNull);
    });

    test('arquivo gigante: recusado antes de ler', () {
      // Um DXF válido com 6 MB de comentário no fim (quem escreve na fila
      // podia fazer o PC da mesa baixar e processar centenas de MB).
      final huge = '$dxf${'999\n${'x' * 999}\n' * 6000}';
      expect(huge.length, greaterThan(QueuedMold.maxFileChars));
      expect(row().dxfProblem(huge), contains('grande demais'));
    });

    test('medida da fila diferente do desenho: avisa', () {
      expect(row(w: 702).dxfProblem(dxf), contains('700'));
      expect(row(h: 248.5).dxfProblem(dxf), isNotNull);
      expect(row(w: 700.9).dxfProblem(dxf), isNull);
    });

    test('arquivo cortado, vazio, com NaN ou acento: avisa', () {
      final cut = dxf.substring(0, dxf.length ~/ 2);
      for (final bad in [
        cut,
        '',
        '0\nEOF\n',
        dxf.replaceFirst('750.000', 'NaN'),
        dxf.replaceFirst('Joao', 'João'),
        dxf.replaceFirst('10\n', 'xx\n'),
      ]) {
        expect(DxfWriter.lineExtents(bad), isNull);
        expect(row().dxfProblem(bad), isNotNull);
      }
    });
  });
}
