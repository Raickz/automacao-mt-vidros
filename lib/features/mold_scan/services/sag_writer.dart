import 'dart:math';

import 'homography.dart';

/// Writes the shape file (.sag) the shop's WGglass / eCutter / Edit-Way
/// chain uses for pieces that are not plain rectangles (it sits in
/// `C:\trajetoria CNC\SHAPE`, named by the code in the eCutter "Forma"
/// column). A plain-text format, worked out from the shop's own files:
///
/// * first line and `;X=`/`;Y=`: the order rectangle, in mm;
/// * `;GEOMETRYSECTION`: one primitive per line, each preceded by
///   `;LATTRIB=0` and `;ORIGINALGROUPID=-1`:
///   `G X Y` starts a contour, `G1 X Y` is a line, `G2`/`G3 X Y I J R` an
///   arc (clockwise / counter-clockwise, centre I,J, radius R);
/// * origin at the rectangle's corner, Y up — the same frame as the DXF.
///
/// Only straight segments are written (the outline is a polyline), which is
/// the one primitive every sample showed. Lines end in CR LF.
class SagWriter {
  /// [points] use image orientation (Y down). The piece is moved to
  /// [padMm] from the rectangle's corner, as in the DXF. [rectWidth] and
  /// [rectHeight] are the order rectangle in whole mm.
  static String write(
    List<Point2D> points, {
    required int rectWidth,
    required int rectHeight,
    double padMm = 0,
  }) {
    if (points.length < 3) {
      throw ArgumentError(
        'Contorno precisa de pelo menos 3 pontos, recebeu ${points.length}',
      );
    }
    if (points.any((p) => !p.x.isFinite || !p.y.isFinite)) {
      throw ArgumentError('Contorno com coordenada inválida (NaN/infinito).');
    }
    final minX = points.map((p) => p.x).reduce(min);
    final maxY = points.map((p) => p.y).reduce(max);
    String f(double v) => v.toStringAsFixed(6);
    String x(Point2D p) => f(p.x - minX + padMm);
    String y(Point2D p) => f(maxY - p.y + padMm);

    final out = StringBuffer();
    void line(String s) => out.write('$s\r\n');
    void primitive(String s) {
      line(';LATTRIB=0');
      line(';ORIGINALGROUPID=-1');
      line(s);
    }

    line('  ${rectWidth.toStringAsFixed(3)} ${rectHeight.toStringAsFixed(3)}');
    for (final h in _header(rectWidth, rectHeight)) {
      line(h);
    }
    line(';GEOMETRYSECTION');
    primitive('GX${x(points.first)}Y${y(points.first)}');
    for (final p in points.skip(1)) {
      primitive('G1X${x(p)}Y${y(p)}');
    }
    primitive('G1X${x(points.first)}Y${y(points.first)}'); // close it
    line(';ENDGEOMETRYSECTION');
    line(';END');
    return out.toString();
  }

  /// The 8-character code to name the file with (like `00050AF0`, the ones
  /// the shop's own system uses): the eCutter keeps the shape's name in a
  /// short fixed field, so a longer name would be cut and the shape lost
  /// when the plan is saved. It is the time in seconds, in hexadecimal: it
  /// never repeats across phones and is far from the system's own codes.
  static String newCode([DateTime? now]) =>
      ((now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000)
          .toRadixString(16)
          .toUpperCase()
          .padLeft(8, '0');

  /// The part of the file that is the same in every sample the shop sent,
  /// except the rectangle.
  static List<String> _header(int w, int h) => [
    ';VER=5.0',
    ';DESC=',
    ';HEADERSECTION',
    ';X=${w.toStringAsFixed(6)}',
    ';Y=${h.toStringAsFixed(6)}',
    ';RX1=2.000000',
    ';RX2=2.000000',
    ';RY1=2.000000',
    ';RY2=2.000000',
    ';ORDERED=1',
    ';DISABLERIF=0',
    ';PRIMTOCUT=3244032',
    ';N=0',
    ';SX=0.000000',
    ';SY=0.000000',
    ';PERIM=0.000000',
    ';LENWORK=0.000000',
    ';LENROUNDEDWORK=0.000000',
    ';AREA=0.000000',
    ';UM=0',
    ';VERSO=0',
    ';LENBARS=0.000000',
    ';NUMBARS=0',
    ';TIPOIMPF=0',
    ';IMPFILE=',
    ';OPSORIGFILE=',
    ';NUMGENERICO=0',
    ';TIPOGENERICO=3',
    ';DESCTIPOGEN=STANDARD',
    ';FIXED=0',
    ';BPROPSHAPE=0',
    ';RFILMIN=0.000000',
    ';RFILALL=0.000000',
    ';DTRIM=0.000000',
    ';MTRIM=0',
    ';MX=0',
    ';MY=0',
    ';DTRIMING=0.000000',
    ';INSMODEING=3',
    ';QUOTAING=1',
    ';DPRIM=1',
    ';ETA=0',
    ';EFIL=1',
    ';EMIR=1',
    ';EINV=1',
    ';BLOCKGEOM=0',
    ';NOME=',
    '__000__;RX1=2.000000',
    '__000__;RX2=2.000000',
    '__000__;RY1=2.000000',
    '__000__;RY2=2.000000',
    ';ENDHEADERSECTION',
    ';MATERIALSECTION',
    ';MATERIALE=',
    ';TIPOMAT=0',
    ';SPESSORE=0.000000',
    ';COLORE=0',
    ';TIPOINC=0',
    ';LARGMAT=0.000000',
    ';SPESSBOCC=0.000000',
    ';ASPESSING=0.000000',
    ';ENDMATERIALSECTION',
    ';OPSPARAMSECTION',
    ';NUMPAR=0',
    ';ENDOPSPARAMSECTION',
    ';QUOTABOX',
    ';QUOTABOX[0]=9999.900000',
    ';QUOTABOX[1]=9999.900000',
    ';QUOTABOX[2]=-9999.900000',
    ';QUOTABOX[3]=-9999.900000',
    ';ENDQUOTABOX',
    ';COORDORIGREL',
    ':COORDORIGREL1=0.000000',
    ':COORDORIGREL2=0.000000',
    ';ENDCOORDORIGREL',
    ';QUOTESHAPE',
    ';ENDQUOTESHAPE',
    ';MACHINES',
    ';MACHINE="",-1,1,0,0,0,-1,0.000000',
    ';ENDMACHINES',
  ];
}
