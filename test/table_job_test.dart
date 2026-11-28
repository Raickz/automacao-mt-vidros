import 'package:flutter_test/flutter_test.dart';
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
}
