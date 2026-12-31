import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/board_corner.dart';
import '../models/board_geometry.dart';
import '../models/mold_board_spec.dart';
import 'background_model.dart';
import 'board_marker_detector.dart';
import 'camera_pose.dart';
import 'contour_extractor.dart';
import 'hole_detector.dart';
import 'homography.dart';
import 'image_rectifier.dart';
import 'marker_scale.dart';
import 'polyline_simplifier.dart';

class MoldScanException implements Exception {
  final String message;
  const MoldScanException(this.message);

  @override
  String toString() => message;
}

class MoldScanResult {
  final List<Point2D> contourMm;

  /// Round holes marked on the mold with marker, in the contour's frame.
  final List<Hole> holes;
  final List<String> warnings;

  /// The flattened (top-down) board photo with the detected contour drawn on
  /// it, so the user can check with their own eyes what was measured.
  final Uint8List? previewPng;

  /// Where the camera was, for the thickness correction; null if it could
  /// not be worked out.
  final CameraPose? cameraPose;

  /// The marker spacing actually used for the scale.
  final BoardGeometry board;

  /// True when that spacing was measured from the QR codes in the photo.
  final bool scaleFromMarkers;

  const MoldScanResult({
    required this.contourMm,
    this.holes = const [],
    required this.board,
    this.warnings = const [],
    this.previewPng,
    this.cameraPose,
    this.scaleFromMarkers = false,
  });
}

/// The whole photo -> contour pipeline in plain Dart (no platform channels,
/// no dart:io), so web, Android and iOS all run identical code.
class MoldScanPipeline {
  // 1px/mm keeps the rectified 2.5m x 1.5m board at ~2500x1500 pixels —
  // about 1mm contour resolution, plenty for glass cutting, and still fast.
  static const pixelsPerMm = 1.0;
  static const simplifyToleranceMm = 0.8;
  // Photos larger than this are downscaled first. 4096 keeps a phone's 12 MP
  // photo whole: a 3.4 m floor area then still gets ~1 px/mm, needed for
  // molds up to 3 m; 48 MP originals would decode far too slowly in Dart.
  static const maxPhotoSide = 4096;
  // Outside the marker papers is not board: wall, floor, a table. The cut
  // papers reach 100mm out from each marker center and the virtual board edge
  // is 150mm out, so ignoring the outer 50mm stops exactly at the paper edge.
  // With the bottom papers flush with the floor, a mold standing on the floor
  // ends there too and is measured whole, with no strip of floor attached.
  static const ignoreBorderMm = 50.0;

  /// A spacing measured with a tape over ~2 m is far more precise than one
  /// extrapolated from 18 cm QR squares: a sheet that curls off the wall
  /// looks narrower, and in a real test the QR were 3.7% off on one axis
  /// and right on the other. So a typed spacing always wins, unless it is
  /// off by more than this, which means it was measured some other way
  /// (paper edges, centers) and the QR are the lesser evil.
  static const maxManualDisagreement = 0.08;

  /// Above this, a typed spacing is used but the user is asked to check it.
  static const checkManualDisagreement = 0.03;

  /// Width change between the upper and lower part of the outline above
  /// which a lean is suspected (see [_taperWarning]).
  static const maxTaper = 0.02;
  static const previewWidth = 1000;
  static const _cornerOrder = [
    BoardCorner.topLeft,
    BoardCorner.topRight,
    BoardCorner.bottomRight,
    BoardCorner.bottomLeft,
  ];

  /// [board] is the marker spacing typed by the user, or null to measure it
  /// from the QR codes. [printedMarkerMm] is the side of the black square as
  /// printed (180 when the PDF was printed at 100%).
  ///
  /// [manualCenters] skips the QR detection: the 4 marker centers marked by
  /// hand on the photo, in the order top-left, top-right, bottom-right,
  /// bottom-left, as fractions (0..1) of the photo's width and height, so
  /// they survive any resizing. The scale then comes only from [board],
  /// which becomes required.
  static Future<MoldScanResult> run(
    Uint8List bytes, {
    BoardGeometry? board,
    double printedMarkerMm = MoldBoardSpec.markerSizeMm,
    List<Point2D>? manualCenters,
    Future<void> Function(String stage)? onStage,
  }) async {
    if (board != null && !board.isUsable) {
      throw const MoldScanException(BoardGeometry.spanHint);
    }
    if (manualCenters != null && (manualCenters.length != 4 || board == null)) {
      throw const MoldScanException(
        'Na calibração manual, informe a distância entre os marcadores (horizontal e vertical) em "Escala".',
      );
    }
    if (!(printedMarkerMm >= 120 && printedMarkerMm <= 240)) {
      throw const MoldScanException(
        'Informe o lado do quadrado preto impresso, em cm (o normal é 18,0).',
      );
    }

    Future<void> stage(String s) async {
      if (onStage == null) return;
      await onStage(s);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }

    await stage('Lendo a foto...');
    var photo = decodePhoto(bytes);
    if (photo.exif.imageIfd.hasOrientation &&
        photo.exif.imageIfd.orientation != 1) {
      photo = img.bakeOrientation(photo);
    }
    return runOnPhoto(
      photo,
      board: board,
      printedMarkerMm: printedMarkerMm,
      manualCenters: manualCenters,
      onStage: onStage,
      validated: true,
    );
  }

  /// Same as [run], from an already decoded, upright 8-bit RGB photo (the
  /// browser decodes JPEGs natively, many times faster than Dart).
  static Future<MoldScanResult> runOnPhoto(
    img.Image photo, {
    BoardGeometry? board,
    double printedMarkerMm = MoldBoardSpec.markerSizeMm,
    List<Point2D>? manualCenters,
    Future<void> Function(String stage)? onStage,
    bool validated = false,
  }) async {
    if (!validated) {
      if (board != null && !board.isUsable) {
        throw const MoldScanException(BoardGeometry.spanHint);
      }
      if (manualCenters != null &&
          (manualCenters.length != 4 || board == null)) {
        throw const MoldScanException(
          'Na calibração manual, informe a distância entre os marcadores (horizontal e vertical) em "Escala".',
        );
      }
      if (!(printedMarkerMm >= 120 && printedMarkerMm <= 240)) {
        throw const MoldScanException(
          'Informe o lado do quadrado preto impresso, em cm (o normal é 18,0).',
        );
      }
      if (photo.width * photo.height > maxPhotoPixels) {
        throw const MoldScanException('A foto é grande demais.');
      }
    }

    Future<void> stage(String s) async {
      if (onStage == null) return;
      await onStage(s);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }

    final warnings = <String>[];
    final longSide = max(photo.width, photo.height);
    if (longSide > maxPhotoSide) {
      final k = maxPhotoSide / longSide;
      photo = img.copyResize(
        photo,
        width: (photo.width * k).round(),
        height: (photo.height * k).round(),
        interpolation: img.Interpolation.average,
      );
    }

    final List<Point2D> srcPixels;
    var geometry = board ?? BoardGeometry.standard;
    var scaleFromMarkers = false;
    if (manualCenters != null) {
      srcPixels = [
        for (final c in manualCenters)
          Point2D(c.x * photo.width, c.y * photo.height),
      ];
      _checkOrder(srcPixels);
      warnings.add(
        'Calibração manual: a precisão depende de onde os 4 pontos foram colocados e da distância digitada '
        'entre os marcadores. Confira com a trena.',
      );
    } else {
      await stage('Procurando os 4 marcadores do quadro...');
      final markers = BoardMarkerDetector().detectFromImage(photo);
      final missing = _cornerOrder
          .where((c) => !markers.containsKey(c))
          .toList();
      if (missing.isNotEmpty) {
        throw MoldScanException(
          'Encontrei só ${markers.length} dos 4 marcadores do quadro. Confira se os 4 estão '
          'inteiros e nítidos na foto, sem reflexo, e se a foto não foi comprimida '
          '(use o arquivo original, não o enviado por WhatsApp).',
        );
      }
      srcPixels = [for (final c in _cornerOrder) markers[c]!.center];
      _checkOrder(srcPixels);

      await stage('Medindo a escala pelos marcadores...');
      final measured = _measureSpacing(
        photo,
        markers,
        srcPixels,
        geometry,
        printedMarkerMm,
      );
      if (measured == null) {
        if (board == null) {
          throw const MoldScanException(
            'Não consegui medir a escala pelos marcadores. Confira se os 4 estão nítidos, retos e da mesma '
            'impressão, ou informe a distância entre eles na configuração da escala.',
          );
        }
        warnings.add(
          'Não consegui conferir a escala pelos QR; usei a distância digitada.',
        );
      } else if (board == null) {
        geometry = measured;
        scaleFromMarkers = true;
      } else {
        final dx = board.spanXMm / measured.spanXMm - 1,
            dy = board.spanYMm / measured.spanYMm - 1;
        if (dx.abs() > maxManualDisagreement ||
            dy.abs() > maxManualDisagreement) {
          warnings.add(
            'A distância digitada não bate com o tamanho dos QR na foto (diferença acima de 8%), então usei a '
            'dos QR. Meça com a trena de fora a fora dos quadrados pretos — da borda de fora de um quadrado preto '
            'até a borda de fora do outro, não da folha — e confira se a impressão saiu a 100% (quadrado de 18,0 cm).',
          );
          geometry = measured;
          scaleFromMarkers = true;
        } else if (dx.abs() > checkManualDisagreement ||
            dy.abs() > checkManualDisagreement) {
          warnings.add(
            'Usei a distância digitada. Pelos QR ela daria ${_pct(dx)} na horizontal e ${_pct(dy)} na vertical '
            'de diferença. Folha ondulada ou descolada engana os QR; se a trena foi medida de fora a fora dos '
            'quadrados pretos, a medida está certa.',
          );
        }
      }
    }
    final pixelToMm = _homography(srcPixels, geometry);
    _checkResolution(srcPixels, geometry, warnings);

    await stage('Corrigindo a perspectiva...');
    final pose = CameraPoseEstimator.estimate(
      pixelToMm: pixelToMm,
      width: photo.width,
      height: photo.height,
    );
    final rectified = ImageRectifier.rectify(
      source: photo,
      pixelToMm: pixelToMm,
      widthMm: geometry.widthMm,
      heightMm: geometry.heightMm,
      pixelsPerMm: pixelsPerMm,
    );

    await stage('Extraindo o contorno do molde...');
    final ContourResult extracted;
    final excluded = [
      for (final c in BoardCorner.values) c.markerExclusionRectMm(geometry),
    ];
    try {
      final background = BackgroundModel.estimate(
        image: rectified,
        pixelsPerMm: pixelsPerMm,
        boardWidthMm: geometry.widthMm,
        boardHeightMm: geometry.heightMm,
      );
      extracted = ContourExtractor.extract(
        image: rectified,
        background: background,
        pixelsPerMm: pixelsPerMm,
        excludedRegionsMm: excluded,
        ignoreBorderMm: ignoreBorderMm,
      );
    } on ContourExtractionException catch (e) {
      throw MoldScanException(
        '${e.message} Confira se o molde está sobre o quadro e se a foto pegou o quadro inteiro.',
      );
    }

    final contour = PolylineSimplifier.simplify(
      extracted.contourMm,
      simplifyToleranceMm,
    );
    final xs = contour.map((p) => p.x), ys = contour.map((p) => p.y);
    final widthMm = xs.reduce(max) - xs.reduce(min);
    final heightMm = ys.reduce(max) - ys.reduce(min);
    if (widthMm < 15 || heightMm < 15) {
      throw const MoldScanException(
        'O objeto encontrado é muito pequeno (menos de 15 mm). Confira se o molde está sobre o '
        'quadro e bem iluminado, sem sombras fortes.',
      );
    }
    if (extracted.touchedSides.isNotEmpty) {
      warnings.add(
        'O molde encosta no limite da área dos marcadores (${extracted.touchedSides.join(', ')}). '
        'Tudo que passa além dos papéis dos QR fica de fora da medida. Se o molde está só apoiado no chão, '
        'rente aos QR de baixo, a medida está certa.',
      );
    }

    if (extracted.touchedRegions.isNotEmpty) {
      const names = {
        BoardCorner.topLeft: 'superior esquerdo',
        BoardCorner.topRight: 'superior direito',
        BoardCorner.bottomRight: 'inferior direito',
        BoardCorner.bottomLeft: 'inferior esquerdo',
      };
      final corners = [
        for (final i in extracted.touchedRegions) names[BoardCorner.values[i]]!,
      ];
      warnings.add(
        'ATENÇÃO: o molde encosta na área do QR ${corners.length == 1 ? 'do canto' : 'dos cantos'} '
        '${corners.join(' e ')}. O app não mede nada ali, então a parte do molde que entrou nessa área '
        'ficou fora do contorno (sai um dente cortado na peça; na prévia, o quadrado vermelho). Afaste o molde pelo menos 2 cm da folha '
        'do QR e tire outra foto.',
      );
    }

    final taper = _taperWarning(contour);
    if (taper != null) warnings.add(taper);

    // Rings of marker on the mold are the holes (tap, sink).
    final holes = HoleDetector.detect(
      image: rectified,
      contourMm: contour,
      pixelsPerMm: pixelsPerMm,
      notes: warnings,
    );

    await stage('Montando a prévia...');
    final preview = _buildPreview(
      rectified,
      contour,
      holes,
      excluded: excluded,
      touched: extracted.touchedRegions,
    );

    return MoldScanResult(
      contourMm: contour,
      holes: holes,
      board: geometry,
      warnings: warnings,
      previewPng: preview,
      cameraPose: pose,
      scaleFromMarkers: scaleFromMarkers,
    );
  }

  /// Largest photo accepted, in pixels (width x height). A 48 MP phone photo
  /// is 48e6; the limit leaves room for that and refuses files that declare
  /// absurd sizes (a small PNG can claim 50000 x 50000, which would need
  /// gigabytes to decode and freeze or kill the browser tab).
  static const maxPhotoPixels = 64e6;

  /// Decodes the photo as 8-bit RGB, whatever the file holds: the marker
  /// detector and the rectifier read raw RGB bytes, so a 16-bit PNG, a
  /// grayscale or paletted file would otherwise be read as garbage and fail
  /// with a misleading "markers not found". The size declared in the header
  /// is checked before decoding anything.
  static img.Image decodePhoto(Uint8List bytes) {
    final decoder = checkedDecoder(bytes);
    img.Image? photo;
    try {
      // Frame 0 only: without it an animated PNG/WebP decodes every frame,
      // and a 1 MB file with 60 frames of 2000 x 2000 took 865 MB and 11 s.
      photo = decoder.decode(bytes, frame: 0);
    } catch (_) {
      throw _unreadable;
    }
    if (photo == null) throw _unreadable;
    return toRgb8(photo);
  }

  static const _unreadable = MoldScanException(
    'Não foi possível ler a imagem enviada. Use uma foto JPG ou PNG.',
  );

  /// Checks, reading only the first bytes, that [bytes] is a JPEG, PNG or
  /// WebP of an acceptable size; throws [MoldScanException] otherwise. For
  /// the browser's own decoder, which must never be handed a decompression
  /// bomb. (The Dart decoders' own header readers scan the whole JPEG, which
  /// took 0.3 s.)
  static void checkHeader(Uint8List bytes) {
    final size = imageSize(bytes);
    if (size == null) throw _unreadable;
    final (w, h) = size;
    if (w <= 0 || h <= 0 || w * h > maxPhotoPixels) {
      throw MoldScanException(
        'A foto é grande demais ($w x $h pixels). Use a foto da câmera do celular, '
        'de até ${(maxPhotoPixels / 1e6).round()} megapixels.',
      );
    }
  }

  /// Width and height declared in a JPEG, PNG or WebP header, or null when
  /// [b] is none of them (or is truncated before the size).
  static (int, int)? imageSize(Uint8List b) {
    int u16be(int i) => (b[i] << 8) | b[i + 1];
    int u32be(int i) =>
        (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
    int u16le(int i) => b[i] | (b[i + 1] << 8);
    int u24le(int i) => b[i] | (b[i + 1] << 8) | (b[i + 2] << 16);
    try {
      if (b.length > 4 && b[0] == 0xFF && b[1] == 0xD8) {
        var i = 2;
        while (i + 9 < b.length) {
          if (b[i] != 0xFF) return null;
          final m = b[i + 1];
          if (m == 0xFF) {
            i++;
            continue;
          }
          // SOF0-SOF15 except DHT (C4), JPG (C8), DAC (CC) carry the size.
          if (m >= 0xC0 && m <= 0xCF && m != 0xC4 && m != 0xC8 && m != 0xCC) {
            return (u16be(i + 7), u16be(i + 5));
          }
          if (m == 0xD8 || (m >= 0xD0 && m <= 0xD7) || m == 0x01) {
            i += 2;
            continue;
          }
          i += 2 + u16be(i + 2);
        }
        return null;
      }
      const png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
      if (b.length >= 24 &&
          [for (var i = 0; i < 8; i++) b[i]].join(',') == png.join(',')) {
        return (u32be(16), u32be(20));
      }
      if (b.length >= 30 &&
          String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') {
        final chunk = String.fromCharCodes(b.sublist(12, 16));
        if (chunk == 'VP8 ') return (u16le(26) & 0x3FFF, u16le(28) & 0x3FFF);
        if (chunk == 'VP8L') {
          final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
          return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
        }
        if (chunk == 'VP8X') return (u24le(24) + 1, u24le(27) + 1);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// The decoder for [bytes] after checking, from the header alone, that it
  /// is a JPEG/PNG/WebP of an acceptable size; throws otherwise. Cheap: run
  /// it before handing a file to any decoder, including the browser's.
  static img.Decoder checkedDecoder(Uint8List bytes) {
    // Own header reader first: it names the problem (size) even where the
    // library's decoders refuse such a file with no reason given.
    checkHeader(bytes);
    const unreadable = _unreadable;
    final img.Decoder decoder;
    final img.DecodeInfo info;
    try {
      // Only what phones produce. The other decoders in package:image (TIFF,
      // PSD, EXR, TGA...) are more exposed to malformed files.
      decoder = <img.Decoder>[
        img.JpegDecoder(),
        img.PngDecoder(),
        img.WebPDecoder(),
      ].firstWhere((d) => d.isValidFile(bytes));
      info = decoder.startDecode(bytes)!;
    } catch (_) {
      // Not JPEG/PNG/WebP (or truncated/empty): no decoder, or no header.
      throw unreadable;
    }
    if (info.width <= 0 ||
        info.height <= 0 ||
        info.width * info.height > maxPhotoPixels) {
      throw MoldScanException(
        'A foto é grande demais (${info.width} x ${info.height} pixels). Use a foto da câmera do celular, '
        'de até ${(maxPhotoPixels / 1e6).round()} megapixels.',
      );
    }
    return decoder;
  }

  /// [photo] as 8-bit RGB without palette, keeping its EXIF (rotation).
  static img.Image toRgb8(img.Image photo) {
    if (photo.format == img.Format.uint8 &&
        photo.numChannels == 3 &&
        !photo.hasPalette) {
      return photo;
    }
    final exif = photo.exif;
    return photo.convert(format: img.Format.uint8, numChannels: 3)..exif = exif;
  }

  /// A mold leaning on the wall with its foot away from it (or lying on a
  /// shim) is not in the markers' plane: the part closer to the camera comes
  /// out bigger. On a straight-sided mold that shows as a width that grows
  /// toward one end. Compares the widths at 20% and 80% of the height.
  static String? _taperWarning(List<Point2D> contour) {
    final ys = contour.map((p) => p.y);
    final y0 = ys.reduce(min), y1 = ys.reduce(max);
    double? widthAt(double f) {
      final y = y0 + (y1 - y0) * f + 0.37; // off the 1 mm grid of the vertices
      final xs = <double>[];
      for (var i = 0; i < contour.length; i++) {
        final a = contour[i], b = contour[(i + 1) % contour.length];
        if ((a.y > y) != (b.y > y)) {
          xs.add(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y));
        }
      }
      if (xs.length < 2) return null;
      return xs.reduce(max) - xs.reduce(min);
    }

    final top = widthAt(0.2), bottom = widthAt(0.8);
    if (top == null || bottom == null || top < 50 || bottom < 50) return null;
    final ratio = bottom / top;
    // Beyond ~15% it is the mold's own shape, not a lean.
    if ((ratio - 1).abs() <= maxTaper || (ratio - 1).abs() > 0.15) return null;
    final pct = ((ratio - 1).abs() * 100)
        .toStringAsFixed(1)
        .replaceAll('.', ',');
    final where = ratio > 1 ? 'de baixo' : 'de cima';
    return 'A parte $where do contorno saiu $pct% mais larga. Se o molde tem os lados paralelos, ele não está '
        'encostado inteiro no plano dos QR (pé afastado da parede, calço, molde inclinado): a parte mais perto da '
        'câmera aparece maior. Deite o molde no chão com os 4 QR no chão em volta, ou apoie molde e QR no mesmo quadro.';
  }

  /// The marker spacing measured from the QR codes themselves: a coarse step
  /// from the finder centers, then a fine one from the black squares' edges.
  /// [guess] only needs to be roughly right. Null if it can't be measured.
  static BoardGeometry? _measureSpacing(
    img.Image photo,
    Map<BoardCorner, DetectedMarker> markers,
    List<Point2D> srcPixels,
    BoardGeometry guess,
    double printedMarkerMm,
  ) {
    final coarse = MarkerScale.measure(
      markers,
      _homography(srcPixels, guess),
      printedMarkerMm,
    );
    if (coarse == null) return null;
    var g = BoardGeometry.fromSpansMm(
      guess.spanXMm / coarse.$1,
      guess.spanYMm / coarse.$2,
    );
    if (!g.isUsable) return null;
    final fine = MarkerScale.refineWithEdges(
      photo,
      _homography(srcPixels, g),
      g,
      markers,
      printedMarkerMm,
    );
    if (fine != null) {
      final refined = BoardGeometry.fromSpansMm(
        g.spanXMm / fine.$1,
        g.spanYMm / fine.$2,
      );
      if (refined.isUsable) g = refined;
    }
    return g;
  }

  static String _pct(double d) =>
      '${(d.abs() * 100).toStringAsFixed(1).replaceAll('.', ',')}%';

  static Homography _homography(List<Point2D> srcPixels, BoardGeometry board) =>
      Homography.fromCorrespondences(srcPixels, [
        for (final c in _cornerOrder) c.knownPositionMm(board),
      ]);

  /// Outline of the areas around the QR where nothing is measured, in the
  /// preview: so the seller sees where the mold must not go.
  static final previewExcludedColor = img.ColorRgb8(255, 255, 255);

  /// The same, for an area the mold reaches into (a piece of it was lost).
  static final previewTouchedColor = img.ColorRgb8(255, 0, 0);

  static Uint8List _buildPreview(
    img.Image rectified,
    List<Point2D> contour,
    List<Hole> holes, {
    List<MmRect> excluded = const [],
    List<int> touched = const [],
  }) {
    final scale = previewWidth / rectified.width;
    final small = img.copyResize(
      rectified,
      width: previewWidth,
      interpolation: img.Interpolation.average,
    );
    int px(double mm) => (mm * pixelsPerMm * scale).round();
    for (var i = 0; i < excluded.length; i++) {
      final r = excluded[i], hit = touched.contains(i);
      img.drawRect(
        small,
        x1: px(r.left),
        y1: px(r.top),
        x2: px(r.right),
        y2: px(r.bottom),
        color: hit ? previewTouchedColor : previewExcludedColor,
        thickness: hit ? 4 : 2,
      );
    }
    final color = img.ColorRgb8(255, 40, 120);
    for (var i = 0; i < contour.length; i++) {
      final a = contour[i], b = contour[(i + 1) % contour.length];
      img.drawLine(
        small,
        x1: (a.x * pixelsPerMm * scale).round(),
        y1: (a.y * pixelsPerMm * scale).round(),
        x2: (b.x * pixelsPerMm * scale).round(),
        y2: (b.y * pixelsPerMm * scale).round(),
        color: color,
        thickness: 3,
      );
    }
    final holeColor = img.ColorRgb8(255, 200, 0);
    for (final h in holes) {
      img.drawCircle(
        small,
        x: (h.x * pixelsPerMm * scale).round(),
        y: (h.y * pixelsPerMm * scale).round(),
        radius: max(2, (h.r * pixelsPerMm * scale).round()),
        color: holeColor,
      );
    }
    // JPEG: several times faster to encode than PNG in Dart, and a photo
    // preview loses nothing visible.
    return Uint8List.fromList(img.encodeJpg(small, quality: 88));
  }

  /// The 4 detected points must form a convex, clockwise (as seen on screen)
  /// quadrilateral in TL, TR, BR, BL order. Anything else means a marker is
  /// stuck on the wrong corner (or the photo is mirrored), which would
  /// silently produce a distorted, wrong-size contour.
  static void _checkOrder(List<Point2D> p) {
    for (var i = 0; i < 4; i++) {
      final a = p[i], b = p[(i + 1) % 4], c = p[(i + 2) % 4];
      final cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
      if (cross <= 0) {
        throw const MoldScanException(
          'Os marcadores aparecem fora de ordem na foto. Confira se cada marcador está colado no '
          'canto indicado na folha (superior esquerdo, superior direito, inferior direito, '
          'inferior esquerdo) e se a foto não está espelhada.',
        );
      }
    }
  }

  static void _checkResolution(
    List<Point2D> p,
    BoardGeometry board,
    List<String> warnings,
  ) {
    double dist(Point2D a, Point2D b) =>
        sqrt(pow(a.x - b.x, 2) + pow(a.y - b.y, 2));
    final pxPerMmX = (dist(p[0], p[1]) + dist(p[3], p[2])) / 2 / board.spanXMm;
    final pxPerMmY = (dist(p[0], p[3]) + dist(p[1], p[2])) / 2 / board.spanYMm;
    final pxPerMm = min(pxPerMmX, pxPerMmY);
    if (pxPerMm < 0.4) {
      warnings.add(
        'Foto com pouca resolução (cerca de ${(1 / pxPerMm).toStringAsFixed(1)} mm por pixel). '
        'Chegue mais perto ou use a câmera em qualidade máxima para mais precisão.',
      );
    }
  }
}
