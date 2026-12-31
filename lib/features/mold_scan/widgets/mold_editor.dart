import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../auth/auth_scope.dart';
import '../../queue/queue_ui.dart';
import '../../queue/table_job.dart';

import '../services/cut_job.dart';
// Loaded only when a PDF is asked for: package:pdf is big and would slow
// down opening the app.
import '../services/cut_report_pdf_builder.dart' deferred as report_pdf;
import '../services/dxf_writer.dart';
import '../services/hole_detector.dart';
import '../services/hole_layout.dart';
import '../services/homography.dart';
import '../services/number_input.dart';
import '../services/mold_outline.dart';
import '../services/mold_store.dart';
import '../services/quote.dart';
import '../services/sag_writer.dart';
import '../services/svg_writer.dart';
import '../services/web_download.dart';
import '../theme/mold_scan_colors.dart';
import '../theme/mold_scan_theme.dart';
import 'project_form.dart';
import 'shape_check.dart';

/// Where an outline sits inside a box of [size] with [pad] around it.
({double k, double dx, double dy}) fitOutline(
  Size size,
  MoldOutline o,
  double pad,
) {
  final k = max(
    0.0,
    min((size.width - 2 * pad) / o.width, (size.height - 2 * pad) / o.height),
  );
  return (
    k: k,
    dx: (size.width - o.width * k) / 2,
    dy: (size.height - o.height * k) / 2,
  );
}

/// Draws an outline fitted in its box: a thumbnail, or (with [dimensions])
/// the editor view with width/height dimension lines, an optional 100 mm
/// grid and an optional measurement between two points.
class OutlinePainter extends CustomPainter {
  final MoldOutline outline;
  final bool dimensions;
  final bool grid;
  final List<Point2D> measure; // 0-2 points, in outline mm
  final int selectedHole; // index in outline.holes, or -1

  OutlinePainter(
    this.outline, {
    this.dimensions = false,
    this.grid = false,
    this.measure = const [],
    this.selectedHole = -1,
  });

  static const editorPad = 40.0;

  @override
  void paint(Canvas canvas, Size size) {
    final o = outline.normalized();
    if (o.width <= 0 || o.height <= 0) return;
    final f = fitOutline(size, o, dimensions ? editorPad : 4);
    Offset at(Point2D p) => Offset(f.dx + p.x * f.k, f.dy + p.y * f.k);

    if (grid) {
      final g = Paint()
        ..color = MoldScanColors.border.withValues(alpha: 0.7)
        ..strokeWidth = 0.6;
      for (var x = 0.0; x <= o.width + 1e-6; x += 100) {
        canvas.drawLine(at(Point2D(x, 0)), at(Point2D(x, o.height)), g);
      }
      for (var y = 0.0; y <= o.height + 1e-6; y += 100) {
        canvas.drawLine(at(Point2D(0, y)), at(Point2D(o.width, y)), g);
      }
    }

    final path = Path();
    for (var i = 0; i < o.points.length; i++) {
      final p = at(o.points[i]);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    path.close();
    for (final h in o.holes) {
      final c = Hole.fromPolygon(h);
      path.addOval(
        Rect.fromCircle(center: at(Point2D(c.x, c.y)), radius: c.r * f.k),
      );
    }
    path.fillType = PathFillType.evenOdd;
    canvas.drawPath(
      path,
      Paint()..color = MoldScanColors.accent.withValues(alpha: 0.14),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = MoldScanColors.cut
        ..style = PaintingStyle.stroke
        ..strokeWidth = dimensions ? 2 : 1.5
        ..strokeJoin = StrokeJoin.round,
    );
    if (selectedHole >= 0 && selectedHole < o.holes.length) {
      final c = Hole.fromPolygon(o.holes[selectedHole]);
      canvas.drawCircle(
        at(Point2D(c.x, c.y)),
        c.r * f.k + 3,
        Paint()
          ..color = MoldScanColors.warning
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    }
    if (!dimensions) return;

    void label(
      String t,
      Offset c, {
      Color color = MoldScanColors.textPrimary,
      Color? bg,
    }) {
      final tp = TextPainter(
        text: TextSpan(
          text: t,
          style: TextStyle(
            color: color,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final r = Rect.fromCenter(
        center: c,
        width: tp.width + 10,
        height: tp.height + 4,
      );
      if (bg != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(r, const Radius.circular(3)),
          Paint()..color = bg,
        );
      }
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    }

    final line = Paint()
      ..color = MoldScanColors.textSecondary
      ..strokeWidth = 1;
    final bottom = at(Point2D(0, o.height)).dy + 16,
        left = at(const Point2D(0, 0)).dx - 16;
    final x0 = at(const Point2D(0, 0)).dx, x1 = at(Point2D(o.width, 0)).dx;
    final y0 = at(const Point2D(0, 0)).dy, y1 = at(Point2D(0, o.height)).dy;
    canvas.drawLine(Offset(x0, bottom), Offset(x1, bottom), line);
    canvas.drawLine(Offset(x0, bottom - 4), Offset(x0, bottom + 4), line);
    canvas.drawLine(Offset(x1, bottom - 4), Offset(x1, bottom + 4), line);
    label('${_mm(o.width)} mm', Offset((x0 + x1) / 2, bottom + 12));
    canvas.drawLine(Offset(left, y0), Offset(left, y1), line);
    canvas.drawLine(Offset(left - 4, y0), Offset(left + 4, y0), line);
    canvas.drawLine(Offset(left - 4, y1), Offset(left + 4, y1), line);
    canvas.save();
    canvas.translate(left - 12, (y0 + y1) / 2);
    canvas.rotate(-pi / 2);
    label('${_mm(o.height)} mm', Offset.zero);
    canvas.restore();

    if (measure.isNotEmpty) {
      final dot = Paint()..color = MoldScanColors.warning;
      for (final p in measure) {
        canvas.drawCircle(at(p), 5, dot);
      }
      if (measure.length == 2) {
        final a = at(measure[0]), b = at(measure[1]);
        canvas.drawLine(a, b, dot..strokeWidth = 2);
        final d = sqrt(
          pow(measure[0].x - measure[1].x, 2) +
              pow(measure[0].y - measure[1].y, 2),
        );
        label(
          '${_mm(d)} mm',
          (a + b) / 2 - const Offset(0, 14),
          color: MoldScanColors.background,
          bg: MoldScanColors.warning,
        );
      }
    }
  }

  static String _mm(double v) => v.toStringAsFixed(1).replaceAll('.', ',');

  @override
  bool shouldRepaint(OutlinePainter old) =>
      old.outline != outline ||
      old.dimensions != dimensions ||
      old.grid != grid ||
      old.measure != measure ||
      old.selectedHole != selectedHole;
}

/// Edits one outline (from the library or from a scan) into the piece to
/// cut: exact width and height (proportion locked or free), rotate/flip,
/// polyline or spline, optional smoothing/simplification, cut margin; then
/// exports DXF, SVG, cut report PDF and QR label, with a quick quote.
class MoldEditor extends StatefulWidget {
  final MoldOutline Function() original;
  final String initialName;
  final String backLabel;
  final VoidCallback onBack;
  final VoidCallback? onSaved;
  final VoidCallback? onDelete;

  /// Offer "Suavizar" and "Simplificar": useful on traced photo contours,
  /// pointless on clean library shapes.
  final bool fromScan;
  final String material;
  final String instructions;
  final String order;
  final String client;
  final String reference;

  /// Size written in the sales order, to compare with the measured piece.
  final double? expectedW;
  final double? expectedH;

  /// The photo of the scan (shown to the table with the mold), if any.
  final Uint8List? photo;
  final double slackMm;

  const MoldEditor({
    super.key,
    required this.original,
    required this.initialName,
    required this.onBack,
    this.backLabel = 'Voltar',
    this.onSaved,
    this.onDelete,
    this.fromScan = false,
    this.material = '',
    this.instructions = '',
    this.order = '',
    this.client = '',
    this.reference = '',
    this.expectedW,
    this.expectedH,
    this.photo,
    this.slackMm = CutJob.defaultSlackMm,
  });

  @override
  State<MoldEditor> createState() => _MoldEditorState();
}

class _MoldEditorState extends State<MoldEditor> {
  late MoldOutline _base; // current orientation, at the starting size
  final _w = TextEditingController();
  final _h = TextEditingController();
  final _margin = TextEditingController(text: '0');
  late final TextEditingController _name = TextEditingController(
    text: widget.initialName,
  );
  late final TextEditingController _material = TextEditingController(
    text: widget.material,
  );
  final _glass = TextEditingController();
  late final TextEditingController _order = TextEditingController(
    text: widget.order,
  );
  late final TextEditingController _client = TextEditingController(
    text: widget.client,
  );
  late final TextEditingController _reference = TextEditingController(
    text: widget.reference,
  );
  late final TextEditingController _slack = TextEditingController(
    text: _fmt(widget.slackMm),
  );
  late final TextEditingController _instructions = TextEditingController(
    text: widget.instructions,
  );
  late final TextEditingController _priceM2;
  late final TextEditingController _priceM;
  final _qty = TextEditingController(text: '1');
  bool _lock = true;
  bool _spline = false;
  bool _smooth = false;
  // Glass is cut with straight edges and smooth curves: on by default for
  // traced photos, whose outline has small jogs and waves.
  late bool _regular = widget.fromScan;
  double _straightTol = 5;
  bool _circle = false; // force a perfect circle on a round mold
  bool _simplify = false;
  bool _grid = false;
  bool _measuring = false;
  List<Point2D> _measure = const [];
  double _ratio = 1; // height / width when the lock was set
  // True once the worker typed a size: from then on the edge options keep
  // it; until then the size follows the styled outline (see [_styled]).
  bool _sizeTyped = false;
  (MoldOutline, bool, double, bool, bool, bool)? _styledKey;
  MoldOutline? _styledCache;
  bool _busy = false;
  // Holes, kept in mm on [_base] (so they stay on the mold when the edge
  // options change) and placed on the piece through the box of [_styled]
  // (so they follow a resize); the diameter is in mm (the drill does not
  // scale).
  List<_EdHole> _holes = [];
  int _sel = -1;
  bool _dragging = false;
  int _rev = 0; // bumps when a hole changes by other means than typing
  // Which border the "Da borda ..." fields measure from (-1 left/top, 1
  // right/bottom), chosen once per hole selection (_sel, _rev): typing a
  // number that takes the hole past the middle must not switch the field to
  // the other border (and take the focus away) mid-typing.
  (int, int)? _nearFor;
  double _nearSideX = -1, _nearSideY = -1;
  int _side = 1; // stretch: 0 left, 1 right, 2 top, 3 bottom
  final _stretch = TextEditingController(text: '10');
  // Erase tool: drag a rectangle over the part that is not the mold.
  bool _erasing = false;
  Offset? _eraseA, _eraseB;
  final List<(MoldOutline, List<_EdHole>, String, String, bool, double)> _eraseUndo = [];

  @override
  void initState() {
    super.initState();
    _base = widget.original().normalized();
    _loadHoles();
    final prices = MoldStore.prices();
    _priceM2 = TextEditingController(text: prices.$1);
    _priceM = TextEditingController(text: prices.$2);
    _resetSize();
  }

  @override
  void dispose() {
    for (final c in [
      _w,
      _h,
      _margin,
      _name,
      _material,
      _glass,
      _order,
      _client,
      _reference,
      _slack,
      _instructions,
      _priceM2,
      _priceM,
      _qty,
      _stretch,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// [_base] with the edge options applied, at its own measured size
  /// (cached: regularizing takes a while and the page rebuilds often).
  MoldOutline get _styled {
    final key = (_base, _regular, _straightTol, _smooth, _simplify, _circle);
    if (_styledCache == null || _styledKey != key) {
      _styledKey = key;
      _styledCache = _base.styled(
        regular: _regular,
        straightToleranceMm: _straightTol,
        smooth: _smooth,
        simplify: _simplify,
        circle: _circle,
      );
    }
    return _styledCache!;
  }

  /// The starting size is the styled outline's own: with straight edges on,
  /// the fitted lines, not the outermost pixel steps of the photo.
  void _resetSize() {
    final o = _styled;
    _w.text = _fmt(o.width);
    _h.text = _fmt(o.height);
    _ratio = o.height / o.width;
    _sizeTyped = false;
  }

  static String _fmt(double v) =>
      v.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '').replaceAll('.', ',');

  static double? _num(TextEditingController c) => parseDecimal(c.text);

  double get _marginMm => _num(_margin) ?? 0;

  double get _slackMm {
    final s = _num(_slack);
    return s == null || s < 0 || s > 1000 ? CutJob.defaultSlackMm : s;
  }

  Quote get _quote => Quote(
    pricePerM2: Quote.unitPrice(parseMoney(_priceM2.text)),
    pricePerMeter: Quote.unitPrice(parseMoney(_priceM.text)),
    quantity: (parseQuantity(_qty.text) ?? 1).clamp(1, 9999),
  );

  /// The outline exactly as it will be written: size, curve type, margin.
  MoldOutline? get _result {
    final w = _num(_w), h = _num(_h);
    if (w == null || h == null || w < 10 || h < 10 || w > 6000 || h > 6000) {
      return null;
    }
    final m = _marginMm;
    if (m.abs() > min(w, h) / 4) return null;
    final st = _styled;
    return placeHolesAndMargin(_sized(w, h), [
      for (final h in _holes)
        if (styledFraction(st, h.x, h.y) case (final fx, final fy)) (fx, fy, h.d),
    ], m);
  }

  /// The piece at the typed size and curve type, before the margin.
  MoldOutline _sized(double w, double h) {
    var o = _styled.resized(w, h);
    if (_spline) o = o.splined();
    return o;
  }

  /// Puts hole [i] at (x, y) of the final piece [r] (with the margin).
  void _moveHole(int i, double x, double y) {
    final w = _num(_w), h = _num(_h);
    if (w == null || h == null) return;
    final f = holeFraction(_sized(w, h), _marginMm, x, y);
    final p = styledPoint(_styled, f.$1.clamp(0.0, 1.0), f.$2.clamp(0.0, 1.0));
    _holes[i].x = p.x;
    _holes[i].y = p.y;
  }

  /// The holes of [_base] (normalized), keeping the typed diameters of [keep].
  void _loadHoles({List<_EdHole>? keep}) {
    final nb = _base;
    _holes = [
      for (var i = 0; i < nb.holes.length; i++)
        () {
          final c = Hole.fromPolygon(nb.holes[i]);
          final d = keep != null && i < keep.length ? keep[i].d : c.diameter;
          return _EdHole(c.x, c.y, d);
        }(),
    ];
    if (_sel >= _holes.length) _sel = -1;
    _rev++;
  }

  /// Runs [f] on the base outline with the holes inside it, so turns, flips
  /// and stretches move them too.
  void _editBase(MoldOutline Function(MoldOutline) f) {
    final withHoles = _base.withHoles([
      for (final h in _holes) Hole(h.x, h.y, 1).polygon(8),
    ]);
    _base = f(withHoles).normalized();
    _loadHoles(keep: _holes);
  }

  void _changed() => setState(() => _measure = const []);

  /// Pulls the chosen side out by the typed centimetres (negative shortens).
  void _doStretch() {
    final cm = parseDecimal(_stretch.text);
    final w = _num(_w), h = _num(_h);
    if (cm == null || cm == 0 || w == null || h == null) return;
    final axisX = _side < 2, far = _side == 1 || _side == 3;
    final mm = cm * 10;
    final nw = axisX ? w + mm : w, nh = axisX ? h : h + mm;
    if (nw < 10 || nh < 10 || nw > 6000 || nh > 6000) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('A medida final ficaria fora de 10 a 6000 mm.')),
      );
      return;
    }
    final st = _styled;
    final scale = axisX ? w / st.width : h / st.height;
    setState(() {
      _editBase((o) => o.stretched(axisX: axisX, far: far, mm: mm / scale));
      _w.text = _fmt(nw);
      _h.text = _fmt(nh);
      _sizeTyped = true;
      _ratio = nh / nw;
      _measure = const [];
    });
  }

  void _onW(String _) {
    _sizeTyped = true;
    final w = _num(_w);
    if (_lock && w != null) _h.text = _fmt(w * _ratio);
    _changed();
  }

  void _onH(String _) {
    _sizeTyped = true;
    final h = _num(_h);
    if (_lock && h != null && _ratio > 0) _w.text = _fmt(h / _ratio);
    _changed();
  }

  void _transform(MoldOutline Function(MoldOutline) f, {bool swaps = false}) {
    final w = _num(_w), h = _num(_h);
    setState(() {
      _editBase(f);
      _measure = const [];
      // A quarter turn swaps the typed width and height.
      if (!_sizeTyped) {
        _resetSize();
      } else if (swaps && w != null && h != null) {
        _w.text = _fmt(h);
        _h.text = _fmt(w);
      }
      final nw = _num(_w), nh = _num(_h);
      if (nw != null && nh != null && nw > 0) _ratio = nh / nw;
    });
  }

  CutJob _job() => CutJob(
    name: _name.text.trim().isEmpty ? 'Molde' : _name.text.trim(),
    order: _order.text.trim(),
    material: _material.text,
    glassThicknessMm: _num(_glass),
    instructions: _instructions.text,
    marginMm: _marginMm,
    spline: _spline,
    quote: _quote,
  );

  String get _fileBase {
    final n = DxfWriter.safeFileBase(_name.text);
    final o = DxfWriter.safeFileBase(_order.text, maxLength: 20);
    final r = _result;
    return '${o.isEmpty ? '' : 'Pedido${o}_'}${n.isEmpty ? 'molde' : n}${r == null ? '' : '_${r.width.round()}x${r.height.round()}mm'}';
  }

  String _dxfText(MoldOutline r) {
    final j = _job();
    return DxfWriter.write(
      r.points,
      holes: r.holes,
      padMm: _slackMm / 2,
      comments: [
        if (j.order.isNotEmpty) 'Pedido: ${j.order}',
        if (_client.text.trim().isNotEmpty) 'Cliente: ${_client.text.trim()}',
        if (_reference.text.trim().isNotEmpty)
          'Referencia: ${_reference.text.trim()}',
        'Projeto: ${j.name}',
        'Medida final: ${r.width.toStringAsFixed(1)} x ${r.height.toStringAsFixed(1)} mm',
        ...orderRectComments(r.width, r.height, _slackMm),
        if (j.material.trim().isNotEmpty) 'Material: ${j.material.trim()}',
        if ((j.glassThicknessMm ?? 0) > 0) 'Espessura: ${j.glassThicknessMm} mm',
        if (j.marginMm != 0) 'Margem de corte: ${_fmt(j.marginMm)} mm',
        if (j.instructions.trim().isNotEmpty)
          'Instrucoes de corte: ${j.instructions.trim()}',
      ],
    );
  }

  Future<void> _dxf() async {
    final r = _result;
    if (r == null) return;
    if (!await confirmShape(
          context,
          r.points,
          expectedW: widget.expectedW,
          expectedH: widget.expectedH,
          extra: holeProblems(r, glassMm: _num(_glass)),
        ) ||
        !mounted) {
      return;
    }
    downloadBytes(_dxfText(r).codeUnits, '$_fileBase.dxf', 'application/dxf');
  }

  String _sagText(MoldOutline r) {
    final (rw, rh) = CutJob.orderRect(r.width, r.height, _slackMm);
    return SagWriter.write(
      r.points,
      rectWidth: rw,
      rectHeight: rh,
      padMm: _slackMm / 2,
      holes: r.holes,
    );
  }

  /// The shape file of the table chain (.sag), same frame as the DXF.
  Future<void> _sag() async {
    final r = _result;
    if (r == null) return;
    if (!await confirmShape(
          context,
          r.points,
          expectedW: widget.expectedW,
          expectedH: widget.expectedH,
          extra: holeProblems(r, glassMm: _num(_glass)),
        ) ||
        !mounted) {
      return;
    }
    final code = SagWriter.newCode();
    downloadBytes(_sagText(r).codeUnits, '$code.sag', 'application/octet-stream');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 15),
        content: Text(
          'Arquivo $code.sag. Copie para a pasta SHAPE do PC do eCutter e digite '
          '$code no campo Forma da peça.',
        ),
      ),
    );
  }

  Future<void> _sendToTable() async {
    final r = _result;
    if (r == null) return;
    final problem = TableJob.missing(
      order: _order.text,
      client: _client.text,
    );
    if (problem != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    if (!await confirmShape(
          context,
          r.points,
          expectedW: widget.expectedW,
          expectedH: widget.expectedH,
          extra: holeProblems(r, glassMm: _num(_glass)),
        ) ||
        !mounted) {
      return;
    }
    await sendToTable(
      context,
      TableJob(
        seller: AuthScope.maybeOf(context)?.userName ?? '',
        order: _order.text,
        client: _client.text,
        reference: _reference.text,
        material: _material.text,
        thicknessMm: _num(_glass),
        widthMm: r.width,
        heightMm: r.height,
        slackMm: _slackMm,
        dxf: _dxfText(r),
        sag: _sagText(r),
        shapeCode: SagWriter.newCode(),
      ),
      photo: widget.photo,
    );
  }

  void _svg() {
    final r = _result;
    if (r == null) return;
    downloadBytes(
      SvgWriter.bytes(r, title: _name.text.trim()),
      '$_fileBase.svg',
      'image/svg+xml',
    );
  }

  Future<void> _pdf({required bool label}) async {
    final r = _result;
    if (r == null || _busy) return;
    setState(() => _busy = true);
    try {
      final job = _job();
      Future<ByteData?> asset(String path) async {
        try {
          return await rootBundle.load(path);
        } catch (_) {
          return null;
        }
      }

      final regular = await asset('assets/fonts/Barlow-Regular.ttf');
      final semi = await asset('assets/fonts/Barlow-SemiBold.ttf');
      await report_pdf.loadLibrary();
      if (label) {
        downloadBytes(
          await report_pdf.CutReportPdfBuilder.label(
            r,
            job,
            regularTtf: regular,
            boldTtf: semi,
          ),
          'etiqueta_$_fileBase.pdf',
          'application/pdf',
        );
      } else {
        final logo = await asset('assets/images/logo.png');
        downloadBytes(
          await report_pdf.CutReportPdfBuilder.report(
            r,
            job,
            logoPng: logo?.buffer.asUint8List(),
            regularTtf: regular,
            boldTtf: semi,
          ),
          'relatorio_$_fileBase.pdf',
          'application/pdf',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _saveToMine() {
    final r = _result;
    if (r == null) return;
    final ok = MoldStore.add(
      _name.text.trim().isEmpty ? 'Molde' : _name.text.trim(),
      r,
    );
    widget.onSaved?.call();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Salvo em "Meus" na Biblioteca, com este tamanho.'
              : 'O navegador não deixou salvar (janela privada?).',
        ),
      ),
    );
  }

  /// The hole under [pos] on the preview, or -1.
  int _holeAt(Offset pos, Size size, MoldOutline r) {
    final o = r.normalized();
    final f = fitOutline(size, o, OutlinePainter.editorPad);
    var best = -1;
    var bestD = double.infinity;
    for (var i = 0; i < o.holes.length; i++) {
      final c = Hole.fromPolygon(o.holes[i]);
      final d = (Offset(f.dx + c.x * f.k, f.dy + c.y * f.k) - pos).distance;
      if (d <= max(c.r * f.k, 14) && d < bestD) {
        best = i;
        bestD = d;
      }
    }
    return best;
  }

  void _panStart(Offset pos, Size size, MoldOutline r) {
    if (_erasing) {
      setState(() {
        _eraseA = pos;
        _eraseB = pos;
      });
      return;
    }
    if (_measuring) return;
    final i = _holeAt(pos, size, r);
    _dragging = i >= 0;
    if (i >= 0) setState(() => _sel = i);
  }

  void _panUpdate(Offset pos, Size size, MoldOutline r) {
    if (_erasing) {
      if (_eraseA != null) setState(() => _eraseB = pos);
      return;
    }
    if (!_dragging || _sel < 0 || _sel >= _holes.length) return;
    final o = r.normalized();
    final f = fitOutline(size, o, OutlinePainter.editorPad);
    if (f.k <= 0 || o.width <= 0 || o.height <= 0) return;
    setState(() {
      _moveHole(_sel, (pos.dx - f.dx) / f.k, (pos.dy - f.dy) / f.k);
      _rev++;
    });
  }

  void _panEnd(Size size, MoldOutline r) {
    _dragging = false;
    final a = _eraseA, b = _eraseB;
    if (!_erasing || a == null || b == null) return;
    setState(() {
      _eraseA = null;
      _eraseB = null;
    });
    if ((a - b).distance < 6) return;
    final o = r.normalized();
    final f = fitOutline(size, o, OutlinePainter.editorPad);
    final w = _num(_w), h = _num(_h);
    if (f.k <= 0 || o.width <= 0 || o.height <= 0 || w == null || h == null) return;
    final nb = _base;
    // Screen -> final piece (with the margin) -> traced outline, the same
    // way the holes are placed.
    final sized = _sized(w, h), st = _styled, m = _marginMm;
    Point2D toBase(double px, double py) {
      final q = holeFraction(sized, m, (px - f.dx) / f.k, (py - f.dy) / f.k);
      return styledPoint(st, q.$1, q.$2);
    }

    final c0 = toBase(min(a.dx, b.dx), min(a.dy, b.dy));
    final c1 = toBase(max(a.dx, b.dx), max(a.dy, b.dy));
    final x0 = c0.x, x1 = c1.x, y0 = c0.y, y1 = c1.y;
    if (nb.erasedRect(x0, y0, x1, y1) == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nada do contorno dentro desse retângulo (ou sobraria quase nada da peça).'),
        ),
      );
      return;
    }
    final sx = w / st.width, sy = h / st.height;
    setState(() {
      _eraseUndo.add((
        _base,
        [for (final e in _holes) _EdHole(e.x, e.y, e.d)],
        _w.text,
        _h.text,
        _sizeTyped,
        _ratio,
      ));
      _holes.removeWhere((e) {
        final x = e.x, y = e.y;
        return x >= x0 && x <= x1 && y >= y0 && y <= y1;
      });
      _editBase((o) => o.erasedRect(x0, y0, x1, y1) ?? o);
      if (!_sizeTyped) {
        _resetSize();
      } else {
        final ns = _styled;
        _w.text = _fmt(ns.width * sx);
        _h.text = _fmt(ns.height * sy);
        _ratio = (ns.height * sy) / (ns.width * sx);
      }
      _erasing = false;
      _sel = -1;
      _measure = const [];
    });
  }

  void _undoErase() {
    if (_eraseUndo.isEmpty) return;
    final u = _eraseUndo.removeLast();
    setState(() {
      _base = u.$1;
      _holes = u.$2;
      _w.text = u.$3;
      _h.text = u.$4;
      _sizeTyped = u.$5;
      _ratio = u.$6;
      _sel = -1;
      _rev++;
      _measure = const [];
    });
  }

  void _tapPreview(Offset pos, Size size, MoldOutline r) {
    if (_erasing) return;
    if (!_measuring) {
      final i = _holeAt(pos, size, r);
      if (i != _sel) setState(() => _sel = i);
      return;
    }
    final o = r.normalized();
    final f = fitOutline(size, o, OutlinePainter.editorPad);
    if (f.k <= 0) return;
    final p = Point2D(
      ((pos.dx - f.dx) / f.k).clamp(0, o.width),
      ((pos.dy - f.dy) / f.k).clamp(0, o.height),
    );
    setState(() => _measure = _measure.length >= 2 ? [p] : [..._measure, p]);
  }

  Widget _section(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: MoldScanType.headline(22)),
        const SizedBox(height: 12),
        ...children,
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final quote = _quote;

    final preview = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 380,
          decoration: BoxDecoration(
            color: MoldScanColors.surface,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: _measuring || _erasing
                  ? MoldScanColors.warning
                  : MoldScanColors.border,
            ),
          ),
          child: r == null
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Digite largura e altura entre 10 e 6000 mm (a margem de corte não pode passar de 1/4 da menor medida).',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: MoldScanColors.textSecondary),
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, c) => MouseRegion(
                    cursor: _measuring
                        ? SystemMouseCursors.precise
                        : MouseCursor.defer,
                    child: GestureDetector(
                      onTapUp: (d) =>
                          _tapPreview(d.localPosition, c.biggest, r),
                      onPanStart: (d) => _panStart(d.localPosition, c.biggest, r),
                      onPanUpdate: (d) =>
                          _panUpdate(d.localPosition, c.biggest, r),
                      onPanEnd: (_) => _panEnd(c.biggest, r),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          CustomPaint(
                            painter: OutlinePainter(
                              r,
                              dimensions: true,
                              grid: _grid,
                              measure: _measure,
                              selectedHole: _sel,
                            ),
                            size: Size.infinite,
                          ),
                          if (_eraseA != null && _eraseB != null)
                            IgnorePointer(
                              child: CustomPaint(
                                painter: _EraseBoxPainter(_eraseA!, _eraseB!),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilterChip(
              avatar: const Icon(Icons.grid_on, size: 16),
              label: const Text('Grade 10 cm'),
              selected: _grid,
              onSelected: (v) => setState(() => _grid = v),
            ),
            FilterChip(
              avatar: const Icon(Icons.straighten, size: 16),
              label: const Text('Medir'),
              selected: _measuring,
              onSelected: (v) => setState(() {
                _measuring = v;
                if (v) _erasing = false;
                _measure = const [];
              }),
            ),
          ],
        ),
        if (_measuring)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Toque em dois pontos do desenho para medir a distância entre eles.',
              style: TextStyle(
                color: MoldScanColors.textSecondary,
                fontSize: 13.5,
              ),
            ),
          ),
        if (r != null) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 22,
            runSpacing: 10,
            children: [
              _stat('Largura final', '${_fmt(r.width)} mm'),
              _stat('Altura final', '${_fmt(r.height)} mm'),
              _stat(
                'Área da peça',
                '${(r.areaMm2 / 1e6).toStringAsFixed(3).replaceAll('.', ',')} m²',
              ),
              _stat(
                'Linha de corte',
                '${(r.perimeterMm / 1000).toStringAsFixed(2).replaceAll('.', ',')} m',
              ),
              _stat('Pontos', '${r.points.length}'),
            ],
          ),
        ],
      ],
    );

    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _name,
          decoration: const InputDecoration(
            labelText: 'Nome do molde / projeto',
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        OrderField(controller: _order, onChanged: (_) => setState(() {})),
        const SizedBox(height: 12),
        TextField(
          controller: _client,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Cliente',
            prefixIcon: Icon(Icons.person_outline),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _reference,
          decoration: const InputDecoration(
            labelText: 'Referência / obra (opcional)',
          ),
        ),
        _section('Medida final', [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _w,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Largura (mm)'),
                  onChanged: _onW,
                ),
              ),
              IconButton(
                tooltip: _lock
                    ? 'Proporção travada: mude uma medida e a outra acompanha'
                    : 'Proporção livre',
                onPressed: () => setState(() {
                  _lock = !_lock;
                  final w = _num(_w), h = _num(_h);
                  if (_lock && w != null && h != null && w > 0) _ratio = h / w;
                }),
                icon: Icon(
                  _lock ? Icons.link : Icons.link_off,
                  color: _lock
                      ? MoldScanColors.accentAlt
                      : MoldScanColors.textSecondary,
                ),
              ),
              Expanded(
                child: TextField(
                  controller: _h,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Altura (mm)'),
                  onChanged: _onH,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _lock
                ? 'Proporção travada.'
                : 'Proporção livre: largura e altura independentes.',
            style: const TextStyle(
              color: MoldScanColors.textSecondary,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _transform((o) => o.rotated90(), swaps: true),
                icon: const Icon(Icons.rotate_90_degrees_cw, size: 18),
                label: const Text('Girar 90°'),
              ),
              OutlinedButton.icon(
                onPressed: () => _transform((o) => o.flippedHorizontally()),
                icon: const Icon(Icons.flip, size: 18),
                label: const Text('Espelhar lados'),
              ),
              OutlinedButton.icon(
                onPressed: () => _transform((o) => o.flippedVertically()),
                icon: const RotatedBox(
                  quarterTurns: 1,
                  child: Icon(Icons.flip, size: 18),
                ),
                label: const Text('Espelhar cima/baixo'),
              ),
              TextButton.icon(
                onPressed: () => setState(() {
                  _base = widget.original().normalized();
                  _loadHoles();
                  _spline = _smooth = _simplify = false;
                  _regular = widget.fromScan;
                  _straightTol = 5;
                  _margin.text = '0';
                  _measure = const [];
                  _resetSize();
                }),
                icon: const Icon(Icons.restart_alt, size: 18),
                label: const Text('Restaurar'),
              ),
            ],
          ),
        ]),
        _section('Furos', [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < _holes.length; i++)
                ChoiceChip(
                  label: Text('Furo ${i + 1} · Ø ${_fmt(_holes[i].d)}'),
                  selected: _sel == i,
                  onSelected: (_) => setState(() {
                    _sel = i;
                    _rev++;
                  }),
                ),
              ActionChip(
                avatar: const Icon(Icons.add, size: 16),
                label: const Text('Adicionar furo'),
                onPressed: () => setState(() {
                  final c = styledPoint(_styled, 0.5, 0.5);
                  _holes.add(_EdHole(c.x, c.y, 10));
                  _sel = _holes.length - 1;
                  _rev++;
                }),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _holes.isEmpty
                ? 'Nenhum furo. Toque em Adicionar furo.'
                : 'Toque num furo no desenho e arraste para mover, ou digite a posição.',
            style: const TextStyle(
              color: MoldScanColors.textSecondary,
              fontSize: 13.5,
            ),
          ),
          if (_sel >= 0 && _sel < _holes.length && r != null) ...[
            const SizedBox(height: 10),
            Builder(builder: (_) {
              final hc = Hole.fromPolygon(r.holes[_sel]);
              final cx = hc.x, cy = hc.y;
              String d(double dx, double dy) {
                final v = r.edgeDistance(cx, cy, dx, dy);
                return v == null ? '-' : _fmt(double.parse(v.toStringAsFixed(1)));
              }

              return Text(
                'Do centro do furo até a borda: esquerda ${d(-1, 0)} · direita ${d(1, 0)} · cima ${d(0, -1)} · baixo ${d(0, 1)} mm',
                style: const TextStyle(
                  color: MoldScanColors.textSecondary,
                  fontSize: 13.5,
                ),
              );
            }),
            const SizedBox(height: 10),
            Builder(builder: (_) {
              final hc = Hole.fromPolygon(r.holes[_sel]);
              final cx = hc.x, cy = hc.y;
              double? edge(double dx, double dy) => r.edgeDistance(cx, cy, dx, dy);
              // measure from the border that is nearer, on each axis, as it
              // was when the hole was picked (see [_nearFor])
              if (_nearFor != (_sel, _rev)) {
                final inf = double.infinity;
                _nearFor = (_sel, _rev);
                _nearSideX = (edge(-1, 0) ?? inf) <= (edge(1, 0) ?? inf) ? -1 : 1;
                _nearSideY = (edge(0, -1) ?? inf) <= (edge(0, 1) ?? inf) ? -1 : 1;
              }
              final nearX = _nearSideX < 0
                  ? ('Da borda esquerda (mm)', -1.0)
                  : ('Da borda direita (mm)', 1.0);
              final nearY = _nearSideY < 0
                  ? ('Da borda de cima (mm)', -1.0)
                  : ('Da borda de baixo (mm)', 1.0);
              return Row(
              children: [
                for (final (label, get, set) in <(
                  String,
                  double,
                  void Function(double)
                )>[
                  (
                    nearX.$1,
                    edge(nearX.$2, 0) ?? cx,
                    (v) {
                      final e = edge(nearX.$2, 0);
                      if (e != null) {
                        _moveHole(_sel, cx + nearX.$2 * e - nearX.$2 * v, cy);
                      }
                    },
                  ),
                  (
                    nearY.$1,
                    edge(0, nearY.$2) ?? cy,
                    (v) {
                      final e = edge(0, nearY.$2);
                      if (e != null) {
                        _moveHole(_sel, cx, cy + nearY.$2 * e - nearY.$2 * v);
                      }
                    },
                  ),
                  ('Ø (mm)', _holes[_sel].d, (v) => _holes[_sel].d = max(1, v)),
                ]) ...[
                  Expanded(
                    child: TextFormField(
                      key: ValueKey('$label-$_sel-$_rev'),
                      initialValue: _fmt(get),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(labelText: label),
                      onChanged: (t) {
                        final v = parseDecimal(t);
                        if (v != null && v > 0) setState(() => set(v));
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            );
            }),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final d in const [6.0, 8.0, 10.0, 12.0, 16.0, 20.0, 30.0, 35.0])
                  OutlinedButton(
                    onPressed: () => setState(() {
                      _holes[_sel].d = d;
                      _rev++;
                    }),
                    child: Text('Ø ${_fmt(d)}'),
                  ),
                TextButton.icon(
                  onPressed: () => setState(() {
                    _holes.removeAt(_sel);
                    _sel = -1;
                    _rev++;
                  }),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Apagar furo'),
                ),
              ],
            ),
          ],
        ]),
        _section('Apagar um pedaço', [
          const Text(
            'Sobrou algo colado na peça (adesivo, pedaço de madeira)? Toque em "Apagar" e arraste um retângulo no desenho cobrindo só essa parte: o contorno dentro dele some e a borda fecha em linha reta.',
            style: TextStyle(
              color: MoldScanColors.textSecondary,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => setState(() {
                  _erasing = !_erasing;
                  if (_erasing) _measuring = false;
                  _eraseA = _eraseB = null;
                }),
                icon: Icon(_erasing ? Icons.close : Icons.crop, size: 18),
                label: Text(_erasing ? 'Cancelar' : 'Apagar pedaço'),
              ),
              OutlinedButton.icon(
                onPressed: _eraseUndo.isEmpty ? null : _undoErase,
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('Desfazer'),
              ),
            ],
          ),
        ]),
        _section('Esticar um lado', [
          const Text(
            'Puxa um lado para fora (ou para dentro, com número negativo): o resto da forma e os cantos ficam como estão.',
            style: TextStyle(
              color: MoldScanColors.textSecondary,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 10),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Esquerda')),
              ButtonSegment(value: 1, label: Text('Direita')),
              ButtonSegment(value: 2, label: Text('Cima')),
              ButtonSegment(value: 3, label: Text('Baixo')),
            ],
            selected: {_side},
            onSelectionChanged: (s) => setState(() => _side = s.first),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _stretch,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Quanto (cm)',
                    hintText: 'ex.: 30',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: _doStretch,
                icon: const Icon(Icons.open_in_full, size: 18),
                label: const Text('Esticar'),
              ),
            ],
          ),
        ]),
        _section('Curva e margem', [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Polilinha')),
              ButtonSegment(value: true, label: Text('Spline (suave)')),
            ],
            selected: {_spline},
            onSelectionChanged: (s) => setState(() => _spline = s.first),
          ),
          const SizedBox(height: 6),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _regular,
            onChanged: (v) => _changedWith(() => _regular = v),
            title: const Text('Bordas retas e curvas (como o vidro)'),
            subtitle: const Text(
              'Troca as ondinhas e degraus da foto por retas e curvas lisas, com cantos certos. '
              'A medida passa a ser a das retas ajustadas, sem os degraus da foto.',
            ),
          ),
          if (_regular && _base.ovalAxes != null) ...[
            Builder(
              builder: (context) {
                final ax = _base.ovalAxes!;
                final pct = ((ax.a - ax.b) / ax.a * 100)
                    .toStringAsFixed(1)
                    .replaceAll('.', ',');
                return SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _circle,
                  onChanged: ax.a / ax.b > 1.12
                      ? null
                      : (v) => _changedWith(() => _circle = v),
                  title: const Text('Forçar círculo perfeito'),
                  subtitle: Text(
                    'O contorno é redondo, mas os eixos diferem $pct%. Se o molde é um círculo, '
                    'o desvio vem da escala da foto (QR fora de esquadro): ligue para usar '
                    'o diâmetro médio.',
                  ),
                );
              },
            ),
          ],
          if (_regular) ...[
            Text(
              'Desvio aceito como reta: ${_straightTol.toStringAsFixed(0)} mm',
              style: const TextStyle(
                color: MoldScanColors.textSecondary,
                fontSize: 13.5,
              ),
            ),
            Slider(
              value: _straightTol,
              min: 2,
              max: 15,
              divisions: 13,
              label: '${_straightTol.toStringAsFixed(0)} mm',
              onChanged: (v) => _changedWith(() => _straightTol = v),
            ),
            const Text(
              'Aumente se um lado reto do molde ainda saiu ondulado (papelão rasgado); diminua se uma '
              'curva suave virou reta.',
              style: TextStyle(
                color: MoldScanColors.textSecondary,
                fontSize: 13,
                height: 1.35,
              ),
            ),
          ],
          if (widget.fromScan) ...[
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _smooth,
              onChanged: (v) => _changedWith(() => _smooth = v),
              title: const Text('Suavizar contorno'),
              subtitle: const Text(
                'Tira os pequenos degraus da foto (a medida acompanha).',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _simplify,
              onChanged: (v) => _changedWith(() => _simplify = v),
              title: const Text('Simplificar (compatibilidade máxima)'),
              subtitle: const Text(
                'Menos segmentos, desvio de até 0,3 mm. Para softwares de corte mais antigos.',
              ),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: 280,
            child: TextField(
              controller: _margin,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Margem de corte (mm)',
                helperText: 'Positivo aumenta, negativo diminui a peça',
              ),
              onChanged: (_) => _changed(),
            ),
          ),
          if (r != null) ...[
            const SizedBox(height: 16),
            OrderRectBox(
              widthMm: r.width,
              heightMm: r.height,
              slack: _slack,
              slackMm: _slackMm,
              onSlackChanged: (_) => setState(() {}),
            ),
          ],
        ]),
        _section('Dados do projeto', [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _material,
                  decoration: const InputDecoration(
                    labelText: 'Material',
                    hintText: 'vidro incolor, espelho',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _glass,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Espessura (mm)',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _instructions,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Instruções de corte',
              hintText: 'ex: lapidação reta, furo de 10 mm',
            ),
          ),
        ]),
        _section('Orçamento rápido', [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _priceM2,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Vidro (R\$/m²)',
                    errorText: _badNumber(_priceM2.text, parseMoney),
                  ),
                  onChanged: (_) => _savePrices(),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _priceM,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Borda (R\$/m)',
                    errorText: _badNumber(_priceM.text, parseMoney),
                  ),
                  onChanged: (_) => _savePrices(),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 70,
                child: TextField(
                  controller: _qty,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Qtd.',
                    errorText: _badNumber(_qty.text, parseQuantity),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (r != null && !quote.isEmpty)
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text:
                        'Área cobrada ${(quote.chargedAreaM2(r) * quote.quantity).toStringAsFixed(3).replaceAll('.', ',')} m² · '
                        'borda ${(quote.edgeMeters(r) * quote.quantity).toStringAsFixed(2).replaceAll('.', ',')} m\n',
                    style: const TextStyle(
                      color: MoldScanColors.textSecondary,
                      fontSize: 14,
                    ),
                  ),
                  TextSpan(
                    text: 'Total ${Quote.brl(quote.total(r))}',
                    style: MoldScanType.readout(26),
                  ),
                ],
              ),
            )
          else
            const Text(
              'O vidro é cobrado pelo retângulo (largura × altura); a borda, pela linha de corte. Os preços ficam salvos neste aparelho.',
              style: TextStyle(
                color: MoldScanColors.textSecondary,
                fontSize: 13.5,
                height: 1.4,
              ),
            ),
        ]),
        _section('Exportar', [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: r == null ? null : _sag,
                icon: const Icon(Icons.download, size: 20),
                label: const Text('SAG (mesa)'),
              ),
              FilledButton.tonalIcon(
                onPressed: r == null ? null : _sendToTable,
                icon: const Icon(Icons.send_outlined, size: 18),
                label: const Text('Enviar para a mesa'),
              ),
              OutlinedButton.icon(
                onPressed: r == null ? null : _dxf,
                icon: const Icon(Icons.download_outlined, size: 18),
                label: const Text('DXF 1:1'),
              ),
              OutlinedButton.icon(
                onPressed: r == null ? null : _svg,
                icon: const Icon(Icons.polyline_outlined, size: 18),
                label: const Text('SVG'),
              ),
              OutlinedButton.icon(
                onPressed: r == null || _busy ? null : () => _pdf(label: false),
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                label: const Text('Relatório PDF'),
              ),
              OutlinedButton.icon(
                onPressed: r == null || _busy ? null : () => _pdf(label: true),
                icon: const Icon(Icons.qr_code_2, size: 18),
                label: const Text('Etiqueta QR'),
              ),
              OutlinedButton.icon(
                onPressed: r == null ? null : _saveToMine,
                icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                label: const Text('Salvar em "Meus"'),
              ),
              if (widget.onDelete != null)
                TextButton.icon(
                  onPressed: () async {
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('Excluir este molde?'),
                        content: const Text(
                          'Ele sai de "Meus" neste aparelho.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: const Text('Cancelar'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(c, true),
                            child: const Text('Excluir'),
                          ),
                        ],
                      ),
                    );
                    if (yes == true) widget.onDelete!();
                  },
                  icon: const Icon(
                    Icons.delete_outline,
                    size: 18,
                    color: MoldScanColors.danger,
                  ),
                  label: const Text(
                    'Excluir',
                    style: TextStyle(color: MoldScanColors.danger),
                  ),
                ),
            ],
          ),
        ]),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back, size: 18),
          label: Text(widget.backLabel),
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, c) {
            if (c.maxWidth >= 860) {
              return _StickyRow(preview: preview, controls: controls);
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [preview, const SizedBox(height: 8), controls],
            );
          },
        ),
      ],
    );
  }

  /// An edge option changed: unless the worker typed a size, the size
  /// follows the new outline (straight edges measure the fitted lines).
  void _changedWith(VoidCallback f) => setState(() {
    f();
    _measure = const [];
    if (!_sizeTyped) _resetSize();
  });

  /// "Inválido" under a typed value that is not read as a number, instead of
  /// leaving it out of the quote without a word.
  static String? _badNumber(String text, num? Function(String) parse) =>
      text.trim().isEmpty || parse(text) != null ? null : 'Inválido';

  void _savePrices() {
    MoldStore.setPrices(_priceM2.text.trim(), _priceM.text.trim());
    setState(() {});
  }

  Widget _stat(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: const TextStyle(
          color: MoldScanColors.textSecondary,
          fontSize: 13,
        ),
      ),
      Text(value, style: MoldScanType.readout(20)),
    ],
  );
}

/// A hole being edited: where (fraction of the piece) and the drill size.
class _EdHole {
  // centre in mm on the editor's traced outline (_base)
  double x;
  double y;
  double d;
  _EdHole(this.x, this.y, this.d);
}

/// The red box dragged to choose what to erase.
class _EraseBoxPainter extends CustomPainter {
  final Offset a, b;
  _EraseBoxPainter(this.a, this.b);

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromPoints(a, b);
    canvas.drawRect(r, Paint()..color = const Color(0x33FF3B30));
    canvas.drawRect(
      r,
      Paint()
        ..color = const Color(0xFFFF3B30)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_EraseBoxPainter o) => o.a != a || o.b != b;
}

/// Preview on the left, controls on the right: the preview follows the page
/// scroll so it stays in view while the worker edits the controls below.
class _StickyRow extends StatelessWidget {
  final Widget preview;
  final Widget controls;
  const _StickyRow({required this.preview, required this.controls});

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        flex: 6,
        child: _Sticky(
          // asking for the position here also rebuilds if it is replaced
          scroll: Scrollable.maybeOf(context)?.position,
          child: preview,
        ),
      ),
      const SizedBox(width: 32),
      Expanded(flex: 5, child: controls),
    ],
  );
}

class _Sticky extends SingleChildRenderObjectWidget {
  final ScrollPosition? scroll;
  const _Sticky({required this.scroll, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSticky(scroll);

  @override
  void updateRenderObject(BuildContext context, _RenderSticky r) =>
      r.scroll = scroll;
}

/// Paints (and hit-tests) its child shifted down so that, when the page is
/// scrolled past the top of the row, the child stays at the top of the
/// window, never beyond the bottom of the row it sits in. Worked out at paint
/// time, so it is never a frame behind the scroll.
class _RenderSticky extends RenderProxyBox {
  _RenderSticky(this._scroll);

  ScrollPosition? _scroll;
  set scroll(ScrollPosition? v) {
    if (identical(v, _scroll)) return;
    if (attached) _scroll?.removeListener(markNeedsPaint);
    _scroll = v;
    if (attached) _scroll?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scroll?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _scroll?.removeListener(markNeedsPaint);
    super.detach();
  }

  double _shift() {
    final row = parent;
    final RenderObject? view = RenderAbstractViewport.maybeOf(this) as RenderObject?;
    if (row is! RenderBox || view is! RenderBox || !row.hasSize) return 0;
    if (!view.hasSize || size.height + 16 > view.size.height) return 0;
    final room = row.size.height - size.height;
    if (room <= 0) return 0;
    final top = row.localToGlobal(Offset.zero, ancestor: view).dy;
    return (-top + 8).clamp(0.0, room);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    if (c != null) context.paintChild(c, offset + Offset(0, _shift()));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final c = child;
    if (c == null) return false;
    return result.addWithPaintOffset(
      offset: Offset(0, _shift()),
      position: position,
      hitTest: (r, p) => c.hitTest(r, position: p),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.translateByDouble(0.0, _shift(), 0.0, 1.0);
}
