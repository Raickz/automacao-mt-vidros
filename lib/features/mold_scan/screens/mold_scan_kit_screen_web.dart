import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../models/board_geometry.dart';
import '../services/camera_pose.dart';
import '../services/hole_detector.dart';
import '../services/homography.dart';
// Deferred: package:pdf only loads when the markers PDF is asked for.
import '../services/mold_board_pdf_builder.dart' deferred as board_pdf;
import '../services/mold_scan_service_web.dart';
import '../services/sag_writer.dart';
import '../services/web_download.dart';
import '../theme/mold_scan_colors.dart';
import '../theme/mold_scan_theme.dart';
import '../widgets/mold_ui.dart';
import '../widgets/project_form.dart';
import '../services/size_check.dart';
import '../widgets/shape_check.dart';
import '../services/mold_outline.dart';
import 'mold_library_page.dart';
import '../services/mold_store.dart';
import '../services/number_input.dart';
import '../widgets/corner_picker.dart';
import '../widgets/mold_editor.dart';
import 'scan_history_page.dart';

import 'package:image/image.dart' as img;

import 'dart:convert';

import '../../auth/auth_scope.dart';
import '../../queue/queue_ui.dart';
import '../../queue/table_job.dart';

class MoldScanKitScreen extends StatefulWidget {
  const MoldScanKitScreen({super.key});

  @override
  State<MoldScanKitScreen> createState() => _MoldScanKitScreenState();
}

class _MoldScanKitScreenState extends State<MoldScanKitScreen> {
  Uint8List? _selectedBytes;
  bool _processing = false;
  bool _generatingBoard = false;
  bool _settingsOpen = false;
  String? _error;
  String _stage = 'Processando...';
  List<String> _warnings = const [];
  List<Point2D>? _contour;
  List<Hole> _holes = const [];
  final Set<int> _holeOff = {}; // holes the user turned off
  Uint8List? _preview;
  CameraPose? _pose;
  BoardGeometry? _resultBoard;
  bool _scaleFromMarkers = false;
  int _tab = 0; // 0 = digitalizar, 1 = biblioteca, 2 = histórico, 3 = mesa
  bool _editing = false; // scan result open in the editor
  bool _picking = false; // manual calibration
  bool _showOriginal = false; // "antes" view of the result

  final _project = ProjectData();
  final _scroll = ScrollController();
  // Optional: left blank, the marker spacing is measured from the QR codes.
  late final _boardWidthController = TextEditingController(
    text: MoldStore.markerSpans().$1,
  );
  late final _boardHeightController = TextEditingController(
    text: MoldStore.markerSpans().$2,
  );
  final _printedController = TextEditingController(text: '18,0');

  @override
  void dispose() {
    _project.dispose();
    _scroll.dispose();
    _boardWidthController.dispose();
    _boardHeightController.dispose();
    _printedController.dispose();
    super.dispose();
  }

  bool get _manualSpans =>
      _boardWidthController.text.trim().isNotEmpty ||
      _boardHeightController.text.trim().isNotEmpty;

  BoardGeometry? get _typedBoard => BoardGeometry.fromMarkerSpans(
    _boardWidthController.text,
    _boardHeightController.text,
    outerEdgesSquareMm: _printedMm ?? 180,
  );

  double? get _printedMm {
    final cm = parseDecimal(_printedController.text);
    return cm == null ? null : cm * 10;
  }

  double get _boardAspect {
    final board = _resultBoard ?? (_manualSpans ? _typedBoard : null);
    return board == null
        ? 250 / 150
        : (board.widthMm / board.heightMm).clamp(0.6, 2.4);
  }

  /// The scale inputs, or null (with the error shown) when they are invalid.
  /// No typed spacing means "measure it from the QR codes".
  ({BoardGeometry? board, double printedMm})? _readScale() {
    void fail(String message) => setState(() {
      _error = message;
      _settingsOpen = true;
    });
    final printed = _printedMm;
    if (printed == null || printed < 120 || printed > 240) {
      fail(
        'Informe o lado do quadrado preto impresso, em cm (impresso a 100% dá 18,0).',
      );
      return null;
    }
    if (!_manualSpans) return (board: null, printedMm: printed);
    final board = _typedBoard;
    if (board == null) {
      fail(
        '${BoardGeometry.spanHint} Ou deixe os dois em branco para a escala sair dos QR (menos preciso).',
      );
      return null;
    }
    return (board: board, printedMm: printed);
  }

  Future<void> _downloadBoard() async {
    setState(() => _generatingBoard = true);
    try {
      await board_pdf.loadLibrary();
      final bytes = await board_pdf.MoldBoardPdfBuilder.buildBytes();
      downloadBytes(
        bytes,
        'marcadores_quadro_referencia.pdf',
        'application/pdf',
      );
    } finally {
      if (mounted) setState(() => _generatingBoard = false);
    }
  }

  Future<void> _pickAndProcess() async {
    final scale = _readScale();
    if (scale == null) return;

    // Resizing in the browser (canvas) bakes in the photo's rotation and
    // spares the pure-Dart decoder from 12-50MP originals.
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 4096,
      maxHeight: 4096,
      imageQuality: 95,
    );
    if (picked == null) return;

    final bytes = await picked.readAsBytes();
    await _process(bytes, scale);
  }

  /// Manual calibration: the 4 marker centers placed by hand.
  Future<void> _processManual(List<Point2D> centers) async {
    final scale = _readScale();
    final bytes = _selectedBytes;
    if (scale == null || bytes == null) return;
    if (scale.board == null) {
      setState(() {
        _error =
            'Na calibração manual, a escala vem da distância entre os marcadores: meça com a trena e '
            'digite em "Escala" (horizontal e vertical).';
        _settingsOpen = true;
      });
      return;
    }
    setState(() => _picking = false);
    await _process(bytes, scale, manualCenters: centers);
  }

  Future<void> _process(
    Uint8List bytes,
    ({BoardGeometry? board, double printedMm}) scale, {
    List<Point2D>? manualCenters,
  }) async {
    setState(() {
      _selectedBytes = bytes;
      _showOriginal = false;
      _editing = false;
      _processing = true;
      _stage = 'Processando...';
      _error = null;
      _warnings = const [];
      _contour = null;
      _preview = null;
      _pose = null;
      _resultBoard = null;
    });
    // Let the progress bar paint before the (UI-thread) processing starts.
    await Future<void>.delayed(const Duration(milliseconds: 80));

    try {
      final result = await MoldScanService().scanContourFromBytes(
        bytes,
        board: scale.board,
        printedMarkerMm: scale.printedMm,
        manualCenters: manualCenters,
        onStage: (stage) async {
          if (mounted) setState(() => _stage = stage);
        },
      );
      if (!mounted) return;
      setState(() {
        _contour = result.contourMm;
        _holes = result.holes;
        _holeOff.clear();
        _warnings = result.warnings;
        _preview = result.previewPng;
        _pose = result.cameraPose;
        _resultBoard = result.board;
        _scaleFromMarkers = result.scaleFromMarkers;
        _processing = false;
      });
      _recordScan(result.contourMm, result.previewPng);
    } on MoldScanException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _processing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Não foi possível processar a imagem. Tente outra foto.';
        _processing = false;
      });
    }
  }

  /// Keeps every finished scan in the history (this device only), so a
  /// measurement survives a reload or a closed tab.
  void _recordScan(List<Point2D> contour, Uint8List? preview) {
    var thumb = '';
    if (preview != null) {
      try {
        final image = img.decodeJpg(preview);
        if (image != null) {
          thumb = base64Encode(
            img.encodeJpg(img.copyResize(image, width: 320), quality: 70),
          );
        }
      } catch (_) {}
    }
    final now = DateTime.now();
    final name = _project.name.text.trim();
    final ok = MoldStore.addToHistory(
      ScanRecord(
        id: now.microsecondsSinceEpoch.toString(),
        date: now,
        name: name.isEmpty ? 'Molde' : name,
        outline: _shownOutline(contour).normalized(),
        thumbJpegBase64: thumb,
      ),
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'O navegador não deixou guardar no histórico (janela privada?).',
          ),
        ),
      );
    }
  }

  /// How far along the scan is when each stage starts, by the time each
  /// stage takes on a phone (the outline is most of it).
  static const _stageProgress = {
    'Lendo a foto...': 0.03,
    'Procurando os 4 marcadores do quadro...': 0.08,
    'Medindo a escala pelos marcadores...': 0.25,
    'Corrigindo a perspectiva...': 0.3,
    'Extraindo o contorno do molde...': 0.4,
    'Montando a prévia...': 0.93,
  };

  void _spansChanged() {
    MoldStore.setMarkerSpans(
      _boardWidthController.text.trim(),
      _boardHeightController.text.trim(),
    );
    setState(() {});
  }

  /// Switches what the page shows and goes back to its top.
  void _view(VoidCallback change) {
    setState(change);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  /// Sends the measured mold to the cutting table's queue.
  Future<void> _sendToTable() async {
    final contour = _contour;
    if (contour == null) return;
    final problem = TableJob.missing(
      order: _project.order.text,
      client: _project.client.text,
    );
    if (problem != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    final shown = _shown(contour);
    if (!await confirmShape(
          context,
          shown,
          expectedW: SizeCheck.parse(_project.expW.text),
          expectedH: SizeCheck.parse(_project.expH.text),
        ) ||
        !mounted) {
      return;
    }
    final xs = shown.map((p) => p.x), ys = shown.map((p) => p.y);
    await sendToTable(
      context,
      TableJob(
        seller: AuthScope.maybeOf(context)?.userName ?? '',
        order: _project.order.text,
        client: _project.client.text,
        reference: _project.reference.text,
        material: _project.material.text,
        thicknessMm: _project.thicknessMm,
        widthMm: xs.reduce(max) - xs.reduce(min),
        heightMm: ys.reduce(max) - ys.reduce(min),
        slackMm: _project.slackMm,
        dxf: _project.dxf(shown, holes: _shownHoles(contour)),
        sag: _project.sag(shown, holes: _shownHoles(contour)),
        shapeCode: SagWriter.newCode(),
      ),
      photo: _preview,
    );
  }

  Future<void> _downloadSag() async {
    final contour = _contour;
    if (contour == null) return;
    final shown = _shown(contour);
    if (!await confirmShape(
          context,
          shown,
          expectedW: SizeCheck.parse(_project.expW.text),
          expectedH: SizeCheck.parse(_project.expH.text),
        ) ||
        !mounted) {
      return;
    }
    final code = SagWriter.newCode();
    downloadBytes(
      _project.sag(shown, holes: _shownHoles(contour)).codeUnits,
      '$code.sag',
      'application/octet-stream',
    );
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

  void _downloadDxf() {
    final contour = _contour;
    if (contour == null) return;
    downloadBytes(
      _project.dxf(_shown(contour), holes: _shownHoles(contour)).codeUnits,
      _project.fileName,
      'application/dxf',
    );
  }

  /// The mold's top face is closer to the camera than the board, so it looks
  /// bigger; take that off using the thickness typed in the project data.
  List<Point2D> _corrected(List<Point2D> contour) =>
      CameraPoseEstimator.correctForThickness(
        contour,
        _pose,
        _project.thicknessMm,
      );

  /// A hole's ring is drawn on the mold's top face: brought down to the
  /// board by the same thickness, as a pure scaling (its centre and diameter
  /// stay exact; the silhouette correction would shrink and shift it).
  List<Point2D> _correctedHole(Hole h) => CameraPoseEstimator.topFaceToBoard(
    h.polygon(),
    _pose,
    _project.thicknessMm,
  );

  MoldOutline _shownOutline(List<Point2D> contour) {
    final corrected = MoldOutline(
      _corrected(contour),
      holes: [
        for (var i = 0; i < _holes.length; i++)
          if (!_holeOff.contains(i)) _correctedHole(_holes[i]),
      ],
    );
    // A piece taped slightly crooked is measured square to its own edges.
    final angle = corrected.straighteningAngle();
    return angle == 0 ? corrected : corrected.rotatedBy(angle);
  }

  List<Point2D> _shown(List<Point2D> contour) => _shownOutline(contour).points;

  List<List<Point2D>> _shownHoles(List<Point2D> contour) =>
      _shownOutline(contour).holes;

  /// The holes found on the mold, each with a switch to leave it out.
  Widget _holesCard(List<Point2D> contour) {
    final all = _holes;
    if (all.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        decoration: BoxDecoration(
          color: MoldScanColors.surface,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: MoldScanColors.accentAlt),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Furos encontrados: ${all.length - _holeOff.length} de ${all.length}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const Text(
              'Entram no SAG e no DXF como círculos perfeitos. Desmarque o que não for furo.',
              style: TextStyle(
                color: MoldScanColors.textSecondary,
                fontSize: 13,
              ),
            ),
            for (var i = 0; i < all.length; i++)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: !_holeOff.contains(i),
                onChanged: (v) => setState(() {
                  v == true ? _holeOff.remove(i) : _holeOff.add(i);
                }),
                title: Text(
                  'Furo ${i + 1} · Ø ${Hole.fromPolygon(_correctedHole(all[i])).diameter.toStringAsFixed(1).replaceAll('.', ',')} mm',
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _resultNote(List<Point2D> raw, List<Point2D> shown) {
    final board = _resultBoard;
    String cm(double mm) => (mm / 10).toStringAsFixed(1).replaceAll('.', ',');
    final sq = _printedMm ?? 180;
    final scale = board == null
        ? ''
        : _scaleFromMarkers
        ? 'Escala pelos QR (menos precisa): de fora a fora dos quadrados pretos daria '
              '${cm(board.spanXMm + sq)} × ${cm(board.spanYMm + sq)} cm. Para precisão de milímetro, meça com a '
              'trena e digite em "Escala". '
        : 'Escala pela trena: ${cm(board.spanXMm + sq)} × ${cm(board.spanYMm + sq)} cm de fora a fora dos '
              'quadrados pretos. ';
    final angle = MoldOutline(_corrected(raw)).straighteningAngle();
    final straight = angle == 0
        ? ''
        : 'O molde estava ${angle.abs().toStringAsFixed(1).replaceAll('.', ',')}° torto na foto; medi '
              'endireitado. ';
    return '$scale$straight${_thicknessNote(raw, _corrected(raw))}';
  }

  String _thicknessNote(List<Point2D> raw, List<Point2D> shown) {
    final t = _project.thicknessMm;
    if (t == null || t <= 0) {
      return 'Sem desconto de espessura. Informe a espessura do molde em "Dados do projeto": o topo do molde '
          'fica mais perto da câmera que o quadro e aparece maior.';
    }
    final pose = _pose;
    if (pose == null) {
      return 'Não foi possível estimar a distância da câmera, então a espessura não foi descontada.';
    }
    if (!CameraPoseEstimator.isPlausibleThickness(t, pose)) {
      return 'A espessura digitada (${t.toStringAsFixed(1).replaceAll('.', ',')} mm) passa de '
          '${CameraPoseEstimator.maxThicknessMm.round()} mm e parece engano de digitação, então NÃO foi '
          'descontada. Confira o campo "Espessura do molde" (em milímetros).';
    }
    double span(List<Point2D> pts, double Function(Point2D) f) =>
        pts.map(f).reduce((a, b) => a > b ? a : b) -
        pts.map(f).reduce((a, b) => a < b ? a : b);
    String mm(double v) => v.toStringAsFixed(1).replaceAll('.', ',');
    final dw = span(raw, (p) => p.x) - span(shown, (p) => p.x);
    final dh = span(raw, (p) => p.y) - span(shown, (p) => p.y);
    return 'Descontei a espessura de ${mm(t)} mm (câmera a cerca de ${mm(pose.heightMm / 1000)} m): '
        '${mm(dw)} mm na largura e ${mm(dh)} mm na altura.';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: LayoutBuilder(
              builder: (context, c) {
                final wide = c.maxWidth >= 900;
                final pad = wide ? 32.0 : 18.0;
                return ListView(
                  controller: _scroll,
                  padding: EdgeInsets.fromLTRB(pad, 18, pad, 40),
                  children: [
                    const MoldTopBar(),
                    const SizedBox(height: 18),
                    SegmentedButton<int>(
                      // Three tabs must fit a 360 px phone: icons only on
                      // wide screens.
                      showSelectedIcon: false,
                      // Four labels on a phone: tighter, so none breaks in two.
                      style: wide
                          ? null
                          : const ButtonStyle(
                              padding: WidgetStatePropertyAll(
                                EdgeInsets.symmetric(horizontal: 2),
                              ),
                              textStyle: WidgetStatePropertyAll(
                                TextStyle(fontSize: 13),
                              ),
                            ),
                      segments: [
                        ButtonSegment(
                          value: 0,
                          icon: wide
                              ? const Icon(Icons.photo_camera_outlined)
                              : null,
                          label: const Text('Digitalizar'),
                        ),
                        ButtonSegment(
                          value: 1,
                          icon: wide
                              ? const Icon(Icons.grid_view_rounded)
                              : null,
                          label: const Text('Biblioteca'),
                        ),
                        ButtonSegment(
                          value: 2,
                          icon: wide ? const Icon(Icons.history) : null,
                          label: const Text('Histórico'),
                        ),
                        ButtonSegment(
                          value: 3,
                          icon: wide
                              ? const Icon(
                                  Icons.precision_manufacturing_outlined,
                                )
                              : null,
                          label: const Text('Mesa'),
                        ),
                      ],
                      selected: {_tab},
                      onSelectionChanged: (s) => setState(() => _tab = s.first),
                    ),
                    SizedBox(height: wide ? 32 : 22),
                    if (_tab == 3)
                      const TableQueuePage()
                    else if (_tab == 2)
                      const ScanHistoryPage()
                    else if (_tab == 1)
                      MoldLibraryPage(
                        scanned: _contour == null
                            ? null
                            : _shownOutline(_contour!),
                      )
                    else if (_editing && _contour != null)
                      MoldEditor(
                        key: ValueKey(_contour),
                        original: () => _shownOutline(_contour!).normalized(),
                        initialName: _project.name.text.trim(),
                        order: _project.order.text.trim(),
                        client: _project.client.text.trim(),
                        expectedW: SizeCheck.parse(_project.expW.text),
                        expectedH: SizeCheck.parse(_project.expH.text),
                        reference: _project.reference.text.trim(),
                        photo: _preview,
                        slackMm: _project.slackMm,
                        material: _project.material.text.trim(),
                        instructions: _project.instructions.text.trim(),
                        fromScan: true,
                        backLabel: 'Voltar ao resultado',
                        onBack: () => _view(() => _editing = false),
                      )
                    else if (_picking && _selectedBytes != null) ...[
                      CornerPicker(
                        photo: _selectedBytes!,
                        onDone: _processManual,
                        onCancel: () => _view(() => _picking = false),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 16),
                        Notice(
                          color: MoldScanColors.danger,
                          icon: Icons.error_outline,
                          messages: [_error!],
                        ),
                      ],
                      const SizedBox(height: 22),
                      _boardSettings(),
                    ] else ...[
                      _header(wide),
                      const SizedBox(height: 22),
                      StageRail(
                        current: _contour != null
                            ? 2
                            : (_selectedBytes != null ? 1 : 0),
                      ),
                      const SizedBox(height: 22),
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 7, child: _mesa()),
                            const SizedBox(width: 36),
                            Expanded(flex: 5, child: _sidebar()),
                          ],
                        )
                      else ...[
                        _mesa(),
                        const SizedBox(height: 22),
                        _sidebar(),
                      ],
                      if (_contour == null) ...[
                        SizedBox(height: wide ? 56 : 40),
                        Text('Como funciona', style: MoldScanType.headline(30)),
                        const SizedBox(height: 16),
                        const HowItWorks(),
                      ],
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(bool wide) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Do molde ao arquivo de corte',
          style: MoldScanType.headline(wide ? 56 : 38),
        ),
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: const Text(
            'Fotografe o molde sobre o quadro de referência. O sistema mede o contorno '
            'e gera o DXF para a mesa de corte.',
            style: TextStyle(
              color: MoldScanColors.textSecondary,
              fontSize: 17,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }

  Widget _mesa() {
    final hasPreview = _preview != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BoardPanel(
          aspectRatio: _boardAspect,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            child: KeyedSubtree(
              key: ValueKey(
                '${_processing}_${hasPreview}_${_selectedBytes != null}_$_showOriginal',
              ),
              child: _mesaContent(),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (hasPreview) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 9, right: 10),
                child: Container(
                  width: 26,
                  height: 3,
                  color: MoldScanColors.cut,
                ),
              ),
              const Expanded(
                child: Text(
                  'Contorno medido, sobre a foto vista de cima. Ele deve acompanhar a borda externa do '
                  'molde, de ponta a ponta. Se não acompanhar, as medidas não valem: refaça a foto. '
                  'Os quadrados brancos em volta dos QR são áreas que o app não mede; se um ficou '
                  'vermelho, o molde entrou nele e perdeu esse pedaço.',
                  style: TextStyle(
                    color: MoldScanColors.textSecondary,
                    fontSize: 14.5,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Depois')),
                  ButtonSegment(value: true, label: Text('Antes')),
                ],
                selected: {_showOriginal},
                onSelectionChanged: (v) =>
                    setState(() => _showOriginal = v.first),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: _processing ? null : _pickAndProcess,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('Enviar outra foto'),
          ),
        ] else
          const Text(
            'O molde precisa estar inteiro no mesmo plano dos QR: deitado no chão com os QR no chão, ou '
            'encostado inteiro no quadro. Molde inclinado ou com o pé afastado da parede sai maior embaixo. '
            'Deixe o molde a pelo menos 2 cm das folhas dos QR. '
            'Mostre os 4 marcadores inteiros e nítidos, de 2 a 3 m, de frente para o quadro. '
            'Use a foto original da câmera, não a enviada por WhatsApp.',
            style: TextStyle(
              color: MoldScanColors.textSecondary,
              fontSize: 14.5,
              height: 1.4,
            ),
          ),
      ],
    );
  }

  Widget _mesaContent() {
    final bytes = _selectedBytes;
    if (_preview != null && _showOriginal && bytes != null) {
      return Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true);
    }
    if (_preview != null) {
      return Semantics(
        label:
            'Foto do quadro vista de cima, com o contorno do molde desenhado',
        image: true,
        child: Image.memory(_preview!, fit: BoxFit.fill, gaplessPlayback: true),
      );
    }
    if (_processing && bytes != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Opacity(opacity: 0.32, child: Image.memory(bytes, fit: BoxFit.cover)),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _stage,
                    style: MoldScanType.headline(24),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: 240,
                    child: LinearProgressIndicator(
                      minHeight: 3,
                      value: _stageProgress[_stage],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    if (bytes != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Opacity(opacity: 0.4, child: Image.memory(bytes, fit: BoxFit.cover)),
          Center(
            child: FilledButton.icon(
              onPressed: _pickAndProcess,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
              label: const Text('Escolher outra foto'),
            ),
          ),
        ],
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Envie a foto do molde\nsobre o quadro',
              style: MoldScanType.headline(26),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _pickAndProcess,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
              label: const Text('Escolher foto'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sidebar() {
    final contour = _contour;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _boardSettings(),
        if (_error != null) ...[
          const SizedBox(height: 16),
          Notice(
            color: MoldScanColors.danger,
            icon: Icons.error_outline,
            messages: [_error!],
          ),
          if (_selectedBytes != null && contour == null && !_processing) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => _view(() {
                _picking = true;
                _error = null;
              }),
              icon: const Icon(Icons.touch_app_outlined, size: 18),
              label: const Text('Marcar os 4 marcadores à mão'),
            ),
          ],
        ],
        if (contour != null) ...[
          const SizedBox(height: 28),
          ListenableBuilder(
            listenable: _project.thickness,
            builder: (context, _) {
              final shown = _shown(contour);
              return MeasurementSummary(
                contour: shown,
                warnings: _warnings,
                note: _resultNote(contour, shown),
              );
            },
          ),
          ListenableBuilder(
            listenable: Listenable.merge([
              _project.expW,
              _project.expH,
              _project.thickness,
            ]),
            builder: (context, _) {
              final shown = _shown(contour);
              final xs = shown.map((p) => p.x), ys = shown.map((p) => p.y);
              final p = SizeCheck.problem(
                w: xs.reduce(max) - xs.reduce(min),
                h: ys.reduce(max) - ys.reduce(min),
                expW: SizeCheck.parse(_project.expW.text),
                expH: SizeCheck.parse(_project.expH.text),
              );
              return p == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Notice(
                        color: MoldScanColors.warning,
                        icon: Icons.straighten,
                        messages: [p],
                      ),
                    );
            },
          ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([_project.thickness, _project.slack]),
            builder: (context, _) {
              final shown = _shown(contour);
              final xs = shown.map((p) => p.x), ys = shown.map((p) => p.y);
              return OrderRectBox(
                widthMm: xs.reduce(max) - xs.reduce(min),
                heightMm: ys.reduce(max) - ys.reduce(min),
                slack: _project.slack,
                slackMm: _project.slackMm,
                onSlackChanged: (_) {},
              );
            },
          ),
          ListenableBuilder(
            listenable: _project.thickness,
            builder: (context, _) => _holesCard(contour),
          ),
          const SizedBox(height: 28),
          ProjectFields(data: _project),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _downloadSag,
              icon: const Icon(Icons.download, size: 20),
              label: const Text('Baixar SAG (mesa)'),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: _sendToTable,
              icon: const Icon(Icons.send_outlined, size: 20),
              label: const Text('Enviar para a mesa'),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _downloadDxf,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('Baixar DXF'),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _view(() => _editing = true),
              icon: const Icon(Icons.tune, size: 18),
              label: const Text('Ajustar medida, margem, PDF e orçamento'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _boardSettings() {
    return Container(
      decoration: BoxDecoration(
        color: MoldScanColors.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: MoldScanColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: () => setState(() => _settingsOpen = !_settingsOpen),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Escala',
                          style: TextStyle(
                            color: MoldScanColors.textSecondary,
                            fontSize: 14.5,
                          ),
                        ),
                        const SizedBox(height: 2),
                        ListenableBuilder(
                          listenable: Listenable.merge([
                            _boardWidthController,
                            _boardHeightController,
                          ]),
                          builder: (context, _) => Text(
                            _manualSpans
                                ? 'Medida: ${_boardWidthController.text} × ${_boardHeightController.text} cm'
                                : 'Automática pelos QR',
                            style: MoldScanType.headline(28),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    _settingsOpen ? 'Fechar' : 'Alterar',
                    style: const TextStyle(
                      color: MoldScanColors.accentAlt,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Icon(
                    _settingsOpen ? Icons.expand_less : Icons.expand_more,
                    color: MoldScanColors.accentAlt,
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            alignment: Alignment.topCenter,
            child: _settingsOpen
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _printedController,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Quadrado preto impresso (cm)',
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'O app mede a escala pelos próprios QR, que são réguas de tamanho conhecido. Meça '
                          'um quadrado preto impresso com a régua: impresso a 100% dá 18,0 cm.',
                          style: TextStyle(
                            color: MoldScanColors.textSecondary,
                            fontSize: 14,
                            height: 1.4,
                          ),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'Distância entre os quadrados pretos, de fora a fora',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _boardWidthController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: const InputDecoration(
                                  labelText: 'Horizontal (cm)',
                                  hintText: 'ex: 197,4',
                                ),
                                onChanged: (_) => _spansChanged(),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: TextField(
                                controller: _boardHeightController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: const InputDecoration(
                                  labelText: 'Vertical (cm)',
                                  hintText: 'ex: 150,0',
                                ),
                                onChanged: (_) => _spansChanged(),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Essencial para precisão de milímetro. Com a trena, meça da borda de fora de um quadrado '
                          'preto até a borda de fora do outro (o preto, não a folha branca): os dois de cima para a '
                          'horizontal, os dois da esquerda para a vertical. Fica salvo neste aparelho; se mudar os QR '
                          'de lugar, meça de novo. Em branco, a escala sai do tamanho dos QR na foto, que erra até 4% '
                          'quando a folha está ondulada ou descolada.',
                          style: TextStyle(
                            color: MoldScanColors.textSecondary,
                            fontSize: 14,
                            height: 1.4,
                          ),
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton.icon(
                          onPressed: _generatingBoard ? null : _downloadBoard,
                          icon: const Icon(Icons.download_outlined, size: 18),
                          label: Text(
                            _generatingBoard
                                ? 'Gerando...'
                                : 'Baixar marcadores em PDF',
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          '4 folhas A4, uma por marcador. Imprima a 100%, recorte na linha tracejada e cole '
                          'um em cada canto do quadro, retos, com a borda do papel a cerca de 5 cm das bordas.',
                          style: TextStyle(
                            color: MoldScanColors.textSecondary,
                            fontSize: 14,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}
