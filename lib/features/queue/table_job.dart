import '../mold_scan/services/cut_job.dart';
import '../mold_scan/services/dxf_writer.dart';

/// A mold sent from the counter to the cutting table's queue.
class TableJob {
  final String seller;
  final String order;
  final String client;
  final String reference;
  final String material;
  final double? thicknessMm;
  final double widthMm;
  final double heightMm;
  final double slackMm;
  final String dxf;

  const TableJob({
    required this.seller,
    required this.order,
    required this.client,
    this.reference = '',
    this.material = '',
    this.thicknessMm,
    required this.widthMm,
    required this.heightMm,
    required this.slackMm,
    required this.dxf,
  });

  /// Why this can't be sent yet, or null. The table needs to know whose
  /// piece it is and which order it belongs to.
  static String? missing({required String order, required String client}) {
    if (order.trim().isEmpty) return 'Preencha o nº do pedido (WGglass).';
    if (client.trim().isEmpty) return 'Preencha o nome do cliente.';
    return null;
  }

  (int, int) get rect => CutJob.orderRect(widthMm, heightMm, slackMm);

  /// The row of the `moldes` table (see admin/banco_schema.sql).
  Map<String, Object?> toRow({String? photoPath}) => {
    'vendedor': seller.trim(),
    'pedido': order.trim(),
    'cliente': client.trim(),
    'referencia': reference.trim(),
    'material': material.trim(),
    'espessura_mm': thicknessMm,
    'largura_mm': widthMm,
    'altura_mm': heightMm,
    'folga_mm': slackMm,
    'ret_largura_mm': rect.$1,
    'ret_altura_mm': rect.$2,
    'dxf': dxf,
    'foto_path': photoPath,
  };
}

enum MoldStatus {
  waiting('aguardando', 'Aguardando corte'),
  cut('cortado', 'Cortado'),
  cancelled('cancelado', 'Cancelado');

  final String value;
  final String label;
  const MoldStatus(this.value, this.label);

  static MoldStatus parse(Object? v) => MoldStatus.values.firstWhere(
    (s) => s.value == v,
    orElse: () => MoldStatus.waiting,
  );
}

/// A row read back from the queue (without the DXF text, fetched on demand).
class QueuedMold {
  final String id;
  final DateTime createdAt;
  final String seller;
  final String order;
  final String client;
  final String reference;
  final String material;
  final double? thicknessMm;
  final double widthMm;
  final double heightMm;
  final int rectWidth;
  final int rectHeight;
  final String? photoPath;
  final MoldStatus status;

  const QueuedMold({
    required this.id,
    required this.createdAt,
    required this.seller,
    required this.order,
    required this.client,
    required this.reference,
    required this.material,
    required this.thicknessMm,
    required this.widthMm,
    required this.heightMm,
    required this.rectWidth,
    required this.rectHeight,
    required this.photoPath,
    required this.status,
  });

  static QueuedMold? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], created = j['criado_em'];
    final w = j['largura_mm'], h = j['altura_mm'];
    final rw = j['ret_largura_mm'], rh = j['ret_altura_mm'];
    if (id is! String || created is! String) return null;
    if (w is! num || h is! num || rw is! num || rh is! num) return null;
    final created0 = DateTime.tryParse(created);
    if (created0 == null) return null;
    String s(String k) => j[k] is String ? j[k] as String : '';
    final t = j['espessura_mm'];
    return QueuedMold(
      id: id,
      createdAt: created0.toLocal(),
      seller: s('vendedor'),
      order: s('pedido'),
      client: s('cliente'),
      reference: s('referencia'),
      material: s('material'),
      thicknessMm: t is num ? t.toDouble() : null,
      widthMm: w.toDouble(),
      heightMm: h.toDouble(),
      rectWidth: rw.round(),
      rectHeight: rh.round(),
      photoPath: j['foto_path'] is String ? j['foto_path'] as String : null,
      status: MoldStatus.parse(j['status']),
    );
  }

  /// `Pedido130918_Joao_Silva_1430x1980mm.dxf`
  String get fileName => DxfWriter.fileName(
    name: client.isEmpty ? 'molde' : client,
    order: order,
    material: '',
    thicknessMm: null,
  ).replaceFirst(
    RegExp(r'\.dxf$'),
    '_${widthMm.round()}x${heightMm.round()}mm.dxf',
  );
}
