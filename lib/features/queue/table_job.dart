import '../mold_scan/services/cut_job.dart';

import 'dart:math';

import '../mold_scan/services/dxf_writer.dart';
import '../mold_scan/services/homography.dart';
import '../mold_scan/services/sag_reader.dart';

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

  /// The shape file for the table (.sag) and its 8-character code: what the
  /// operator copies into the SHAPE folder and types in the eCutter.
  final String sag;
  final String shapeCode;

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
    required this.sag,
    required this.shapeCode,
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
    'sag': sag,
    'codigo_forma': shapeCode,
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

  /// The 8-character code of the .sag (null for molds sent before it).
  final String? shapeCode;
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
    required this.shapeCode,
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
      photoPath: safePhotoPath(j['foto_path']),
      shapeCode: safeShapeCode(j['codigo_forma']),
      status: MoldStatus.parse(j['status']),
    );
  }

  /// [v] when it is a photo path the app itself makes (`<user id>/<ms>.png`),
  /// else null. The path comes from the shared table and is put into the
  /// storage URL: something like `../../rest/v1/...` would make the browser
  /// call another endpoint with this user's login.
  static String? safePhotoPath(Object? v) =>
      v is String && RegExp(r'^[0-9A-Za-z-]{1,64}/\d{1,20}\.png$').hasMatch(v)
      ? v
      : null;

  /// [v] when it is a shape code the app itself makes (8 hexadecimal
  /// characters), else null: it becomes a file name on the table's PC.
  static String? safeShapeCode(Object? v) =>
      v is String && RegExp(r'^[0-9A-F]{8}$').hasMatch(v) ? v : null;

  /// The shape codes used by more than one of [molds]. The code is the time
  /// in seconds, so two phones sending in the same second get the same one;
  /// on the table's PC the second file would overwrite the first in the
  /// SHAPE folder and the eCutter would cut the wrong piece.
  static Set<String> repeatedCodes(Iterable<QueuedMold> molds) {
    final seen = <String>{}, repeated = <String>{};
    for (final m in molds) {
      final c = m.shapeCode;
      if (c != null && !seen.add(c)) repeated.add(c);
    }
    return repeated;
  }

  /// `6A3F1C20.sag`, or null for a mold with no shape file.
  String? get sagFileName => shapeCode == null ? null : '$shapeCode.sag';

  /// Why the SAG downloaded from the queue should not go to the table as is,
  /// or null when it is fine: it must read back as a .sag, with one closed
  /// outline whose size is the one shown in the queue (within 1 mm) inside
  /// the order rectangle shown (within 1 mm).
  /// Largest SAG or DXF the queue hands to the table (a real one is a few
  /// hundred KB at most). Anything bigger is refused before it is parsed or
  /// saved: someone writing to the queue could otherwise make the table PC
  /// download and chew on hundreds of MB.
  static const maxFileChars = 5000000;

  static const _tooBig =
      'O arquivo deste molde é grande demais (mais de 5 MB) para ser um molde do app.';

  String? sagProblem(String sag) {
    if (sag.length > maxFileChars) return _tooBig;
    final shape = SagReader.parse(sag);
    if (shape == null) {
      return 'O SAG deste molde está incompleto ou não é um SAG do app.';
    }
    if (!shape.arcsConsistent()) {
      return 'Um arco do SAG não fecha com o próprio raio (arquivo alterado ou danificado).';
    }
    final rings = shape.contours();
    if (rings.isEmpty || rings.any((c) => c.length < 4)) {
      return 'O SAG deste molde não tem um contorno completo.';
    }
    double extent(List<Point2D> c) {
      final xs = c.map((p) => p.x), ys = c.map((p) => p.y);
      return (xs.reduce(max) - xs.reduce(min)) *
          (ys.reduce(max) - ys.reduce(min));
    }

    // The outline is the biggest contour; the others are holes (circles).
    final r = rings.reduce((a, b) => extent(a) >= extent(b) ? a : b);
    for (final c in rings) {
      if (identical(c, r)) continue;
      final cx = c.map((p) => p.x).reduce((a, b) => a + b) / c.length;
      final cy = c.map((p) => p.y).reduce((a, b) => a + b) / c.length;
      final minX = r.map((p) => p.x).reduce(min),
          maxX = r.map((p) => p.x).reduce(max);
      final minY = r.map((p) => p.y).reduce(min),
          maxY = r.map((p) => p.y).reduce(max);
      if (cx < minX || cx > maxX || cy < minY || cy > maxY) {
        return 'Um furo do SAG está fora do desenho do molde.';
      }
    }
    if ((r.first.x - r.last.x).abs() > 0.01 ||
        (r.first.y - r.last.y).abs() > 0.01) {
      return 'O contorno do SAG não fecha.';
    }
    final xs = r.map((p) => p.x), ys = r.map((p) => p.y);
    final w = xs.reduce(max) - xs.reduce(min);
    final h = ys.reduce(max) - ys.reduce(min);
    if ((w - widthMm).abs() > 1 || (h - heightMm).abs() > 1) {
      return 'O desenho do SAG mede ${w.toStringAsFixed(0)} × '
          '${h.toStringAsFixed(0)} mm, mas a fila diz '
          '${widthMm.toStringAsFixed(0)} × ${heightMm.toStringAsFixed(0)} mm.';
    }
    if ((shape.width - rectWidth).abs() > 1 ||
        (shape.height - rectHeight).abs() > 1) {
      return 'O retângulo do SAG (${shape.width.toStringAsFixed(0)} × '
          '${shape.height.toStringAsFixed(0)}) não é o da fila '
          '($rectWidth × $rectHeight).';
    }
    return null;
  }

  /// Why the DXF downloaded from the queue should not go to the table as is,
  /// or null when it is fine: it must be a whole DXF (ends in EOF, plain
  /// text, has the LINEs of the outline) and its outline must have the size
  /// shown in the queue, within 1 mm. Catches a file cut short in transit or
  /// a row edited by hand whose numbers no longer match the drawing.
  String? dxfProblem(String dxf) {
    if (dxf.length > maxFileChars) return _tooBig;
    final size = DxfWriter.lineExtents(dxf);
    if (size == null) {
      return 'O DXF deste molde está incompleto ou não é um DXF do app.';
    }
    if ((size.$1 - widthMm).abs() > 1 || (size.$2 - heightMm).abs() > 1) {
      return 'O desenho do DXF mede ${size.$1.toStringAsFixed(0)} × '
          '${size.$2.toStringAsFixed(0)} mm, mas a fila diz '
          '${widthMm.toStringAsFixed(0)} × ${heightMm.toStringAsFixed(0)} mm.';
    }
    return null;
  }

  /// `Pedido130918_Joao_Silva_1430x1980mm.dxf`
  String get fileName =>
      DxfWriter.fileName(
        name: client.isEmpty ? 'molde' : client,
        order: order,
        material: '',
        thicknessMm: null,
      ).replaceFirst(
        RegExp(r'\.dxf$'),
        '_${widthMm.round()}x${heightMm.round()}mm.dxf',
      );
}
