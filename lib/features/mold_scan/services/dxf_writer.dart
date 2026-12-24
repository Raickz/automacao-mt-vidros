import 'dart:math';

import 'hole_detector.dart';
import 'homography.dart';

/// Writes a DXF file with the closed contour as one LINE per segment, in
/// millimeters.
///
/// LINE is the oldest DXF entity (R12), so every CAD/CAM reader accepts it. A
/// hand-written LWPOLYLINE is not safe: readers like `ezdxf` reject it unless
/// it carries R2000 subclass markers and a version header, and nothing here
/// has been tried in the shop's own CAM software.
///
/// Input points use image orientation (Y grows downward, origin wherever the
/// photo put it). DXF/CAM software is Y-up, so the shape is flipped
/// vertically and moved to the origin — otherwise the CNC would cut a mirror
/// image of the mold, which only shows up on asymmetric pieces.
class DxfWriter {
  /// [comments] are written as DXF comment lines (code 999) at the top, so
  /// the project data typed by the worker (material, thickness, cutting
  /// instructions) travels inside the file. Comments are plain ASCII.
  /// [padMm] moves the shape that far from the origin in X and Y, so the
  /// origin is the corner of the order's glass rectangle around it.
  static String write(
    List<Point2D> points, {
    String layer = 'MOLDE',
    List<String> comments = const [],
    double padMm = 0,
    List<List<Point2D>> holes = const [],
  }) {
    if (points.length < 3) {
      throw ArgumentError(
        'Contorno precisa de pelo menos 3 pontos, recebeu ${points.length}',
      );
    }
    // "NaN" or "Infinity" in a coordinate breaks the DXF for the CAM (or,
    // worse, is read as 0): refuse instead of writing a broken file.
    if (points.any((p) => !p.x.isFinite || !p.y.isFinite)) {
      throw ArgumentError('Contorno com coordenada inválida (NaN/infinito).');
    }
    // A hole with no points, NaN or a radius <= 0 would write "NaN" or a
    // zero circle into the file: refuse it like a broken outline.
    Hole.checkRings(holes);

    final minX = points.map((p) => p.x).reduce(min);
    final maxY = points.map((p) => p.y).reduce(max);

    final buffer = StringBuffer();
    void pair(int code, Object value) {
      buffer.writeln(code);
      buffer.writeln(value);
    }

    for (final comment in comments) {
      for (final line in comment.split(RegExp(r'[\r\n]+'))) {
        if (line.trim().isNotEmpty) pair(999, _ascii(line.trim()));
      }
    }

    pair(0, 'SECTION');
    pair(2, 'HEADER');
    pair(9, r'$INSUNITS');
    pair(70, 4); // millimeters
    pair(0, 'ENDSEC');

    pair(0, 'SECTION');
    pair(2, 'ENTITIES');

    String x(Point2D p) => (p.x - minX + padMm).toStringAsFixed(3);
    String y(Point2D p) => (maxY - p.y + padMm).toStringAsFixed(3);
    for (var i = 0; i < points.length; i++) {
      final a = points[i], b = points[(i + 1) % points.length];
      pair(0, 'LINE');
      pair(8, layer);
      pair(10, x(a));
      pair(20, y(a));
      pair(11, x(b));
      pair(21, y(b));
    }

    // Round holes marked on the mold: one CIRCLE each, on its own layer.
    for (final ring in holes) {
      final h = Hole.fromPolygon(ring);
      pair(0, 'CIRCLE');
      pair(8, 'FUROS');
      pair(10, (h.x - minX + padMm).toStringAsFixed(3));
      pair(20, (maxY - h.y + padMm).toStringAsFixed(3));
      pair(40, h.r.toStringAsFixed(3));
    }

    pair(0, 'ENDSEC');
    pair(0, 'EOF');

    return buffer.toString();
  }

  /// File name carrying what the operator needs at a glance, e.g.
  /// `Pedido130918_Porta_01_vidro_4mm.dxf`.
  /// Width and height (mm) spanned by the LINE entities of [dxf], or null
  /// when it is not a complete plain-text DXF: non-ASCII text, no final EOF,
  /// fewer than 3 LINEs, or a coordinate that is not a finite number.
  static (double, double)? lineExtents(String dxf) {
    if (dxf.codeUnits.any(
      (c) => c > 126 || (c < 32 && c != 10 && c != 13 && c != 9),
    )) {
      return null;
    }
    final lines = dxf.split(RegExp(r'\r?\n')).map((l) => l.trim()).toList();
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    if (lines.length < 2 ||
        lines.last != 'EOF' ||
        lines[lines.length - 2] != '0') {
      return null;
    }
    var minX = double.infinity, maxX = -double.infinity;
    var minY = double.infinity, maxY = -double.infinity;
    var count = 0;
    var inLine = false;
    for (var i = 0; i + 1 < lines.length; i += 2) {
      final code = int.tryParse(lines[i]);
      if (code == null) return null;
      final value = lines[i + 1];
      if (code == 0) {
        inLine = value == 'LINE';
        if (inLine) count++;
        continue;
      }
      if (!inLine || !const {10, 11, 20, 21}.contains(code)) continue;
      final v = double.tryParse(value);
      if (v == null || !v.isFinite) return null;
      if (code == 10 || code == 11) {
        minX = min(minX, v);
        maxX = max(maxX, v);
      } else {
        minY = min(minY, v);
        maxY = max(maxY, v);
      }
    }
    if (count < 3 || !minX.isFinite || !minY.isFinite) return null;
    return (maxX - minX, maxY - minY);
  }

  static String fileName({
    required String name,
    String order = '',
    String material = '',
    double? thicknessMm,
  }) {
    final base = safeFileBase(name);
    final ord = safeFileBase(order, maxLength: 20);
    final mat = safeFileBase(material, maxLength: 30).toLowerCase();
    final thickness =
        (thicknessMm != null && thicknessMm.isFinite && thicknessMm > 0)
        ? '${thicknessMm == thicknessMm.roundToDouble() ? thicknessMm.round() : thicknessMm}mm'
        : '';
    return '${[if (ord.isNotEmpty) 'Pedido$ord', base.isEmpty ? 'molde' : base, mat, thickness].where((p) => p.isNotEmpty).join('_')}.dxf';
  }

  /// [s] reduced to a safe file-name piece: accents folded ("Área" ->
  /// "Area"), anything but letters, digits, '-' and '_' turned into '_' (so
  /// no '/', '..', ':' or control characters reach the file name), and at
  /// most [maxLength] characters. Empty when nothing usable is left.
  static String safeFileBase(String s, {int maxLength = 60}) {
    var out = _ascii(s.trim())
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (out.length > maxLength) {
      out = out.substring(0, maxLength).replaceAll(RegExp(r'_+$'), '');
    }
    return out;
  }

  static const _accented = 'áàâãäéèêëíìîïóòôõöúùûüçñÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑ';
  static const _plain = 'aaaaaeeeeiiiiooooouuuucnAAAAAEEEEIIIIOOOOOUUUUCN';

  static String _ascii(String s) {
    final out = StringBuffer();
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      final i = _accented.indexOf(ch);
      if (i >= 0) {
        out.write(_plain[i]);
      } else {
        out.write(rune >= 32 && rune < 127 ? ch : '?');
      }
    }
    return out.toString();
  }
}
