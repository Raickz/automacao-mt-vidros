import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_writer.dart';

void main() {
  // Image orientation (Y down): a 100 x 50 rectangle with a cut corner.
  final shape = [
    const Point2D(0, 0),
    const Point2D(80, 0),
    const Point2D(100, 20),
    const Point2D(100, 50),
    const Point2D(0, 50),
  ];

  test('retângulo na primeira linha e no cabeçalho, linhas em CR LF', () {
    final s = SagWriter.write(shape, rectWidth: 200, rectHeight: 150, padMm: 50);
    final lines = s.split('\r\n');
    expect(lines.first, '  200.000 150.000');
    expect(lines, contains(';X=200.000000'));
    expect(lines, contains(';Y=150.000000'));
    expect(lines, contains(';GEOMETRYSECTION'));
    expect(lines[lines.length - 2], ';END');
    expect(s.contains('\n') && !s.replaceAll('\r\n', '').contains('\n'), isTrue);
  });

  test('cada comando vem com ;LATTRIB e ;ORIGINALGROUPID, Y para cima e folga', () {
    final s = SagWriter.write(shape, rectWidth: 200, rectHeight: 150, padMm: 50);
    final lines = s.split('\r\n');
    final i = lines.indexOf(';GEOMETRYSECTION');
    // Start at the top-left corner of the image = (0, 50) once flipped, +50.
    expect(lines[i + 1], ';LATTRIB=0');
    expect(lines[i + 2], ';ORIGINALGROUPID=-1');
    expect(lines[i + 3], 'GX50.000000Y100.000000');
    final cmds = lines.where((l) => RegExp(r'^G\d?X').hasMatch(l)).toList();
    // start + 4 lines + the closing line
    expect(cmds.length, 6);
    expect(cmds[1], 'G1X130.000000Y100.000000');
    expect(cmds[2], 'G1X150.000000Y80.000000');
    expect(cmds.last, cmds.first.replaceFirst('G', 'G1'));
    expect(lines.where((l) => l == ';LATTRIB=0').length, cmds.length);
  });

  test('contorno inválido é recusado', () {
    expect(
      () => SagWriter.write(shape.take(2).toList(), rectWidth: 1, rectHeight: 1),
      throwsArgumentError,
    );
    expect(
      () => SagWriter.write(
        [const Point2D(0, 0), const Point2D(double.nan, 1), const Point2D(2, 2)],
        rectWidth: 1,
        rectHeight: 1,
      ),
      throwsArgumentError,
    );
  });

  test('código do arquivo: 8 caracteres hexadecimais, muda a cada segundo', () {
    final a = SagWriter.newCode(DateTime.utc(2026, 12, 1, 12));
    final b = SagWriter.newCode(DateTime.utc(2026, 12, 1, 12, 0, 1));
    expect(a, matches(RegExp(r'^[0-9A-F]{8}$')));
    expect(b, matches(RegExp(r'^[0-9A-F]{8}$')));
    expect(a, isNot(b));
    expect(SagWriter.newCode(), matches(RegExp(r'^[0-9A-F]{8}$')));
  });

  // Local check against a real file from the shop: set SAG_SAMPLE to its path.
  test('cabeçalho igual ao de um .sag real da loja', () {
    final path = Platform.environment['SAG_SAMPLE'];
    if (path == null || !File(path).existsSync()) {
      return; // no sample on this machine
    }
    final real = File(path).readAsStringSync().split('\r\n');
    final ours = SagWriter.write(
      shape,
      rectWidth: 795,
      rectHeight: 2089,
    ).split('\r\n');
    final cut = real.indexOf(';GEOMETRYSECTION');
    expect(ours.sublist(0, cut + 1), real.sublist(0, cut + 1));
    expect(ours.sublist(ours.length - 3), real.sublist(real.length - 3));
  });
}
