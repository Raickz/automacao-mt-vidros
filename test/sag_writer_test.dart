import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_reader.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_writer.dart';

/// Distance from [p] to the closed polyline [ring].
double _distToRing(Point2D p, List<Point2D> ring) {
  var best = double.infinity;
  for (var i = 0; i < ring.length - 1; i++) {
    final a = ring[i], b = ring[i + 1];
    final dx = b.x - a.x, dy = b.y - a.y;
    final l2 = dx * dx + dy * dy;
    final t = l2 == 0
        ? 0.0
        : (((p.x - a.x) * dx + (p.y - a.y) * dy) / l2).clamp(0.0, 1.0);
    final d = sqrt(pow(p.x - (a.x + t * dx), 2) + pow(p.y - (a.y + t * dy), 2));
    best = min(best, d);
  }
  return best;
}

double _area(List<Point2D> p) {
  var a = 0.0;
  for (var i = 0; i < p.length - 1; i++) {
    a += p[i].x * p[i + 1].y - p[i + 1].x * p[i].y;
  }
  return a / 2;
}

/// A rectangle with rounded corners, points every [step] mm (image frame).
List<Point2D> _roundedRect(double w, double h, double r, {double step = 2}) {
  final pts = <Point2D>[];
  void arc(double cx, double cy, double a0) {
    final n = (r * pi / 2 / step).ceil();
    for (var k = 0; k <= n; k++) {
      final a = a0 + (pi / 2) * k / n;
      pts.add(Point2D(cx + r * cos(a), cy + r * sin(a)));
    }
  }

  arc(w - r, r, -pi / 2); // top right
  arc(w - r, h - r, 0); // bottom right
  arc(r, h - r, pi / 2); // bottom left
  arc(r, r, pi); // top left
  return pts;
}

List<Point2D> _circle(double r, {double step = 2}) {
  final n = (2 * pi * r / step).ceil();
  return [
    for (var k = 0; k < n; k++)
      Point2D(r + r * cos(2 * pi * k / n), r + r * sin(2 * pi * k / n)),
  ];
}

/// The outline as the file stores it: read back and turned into points, to
/// compare with what went in (same frame as [SagWriter.write]).
List<Point2D> _roundTrip(List<Point2D> pts, {double pad = 0}) {
  final text = SagWriter.write(
    pts,
    rectWidth: 2000,
    rectHeight: 2000,
    padMm: pad,
  );
  return SagReader.parse(text)!.contours().single;
}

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

  test('polígono: só retas, Y para cima, folga, anti-horário, fecha no início', () {
    final s = SagWriter.write(shape, rectWidth: 200, rectHeight: 150, padMm: 50);
    final lines = s.split('\r\n');
    final i = lines.indexOf(';GEOMETRYSECTION');
    expect(lines[i + 1], ';LATTRIB=0');
    expect(lines[i + 2], ';ORIGINALGROUPID=-1');
    // Starts at the lowest-left vertex: image (0, 50) -> (0, 0) + pad.
    expect(lines[i + 3], 'GX50.000000Y50.000000');
    final cmds = lines.where((l) => RegExp(r'^G\d?X').hasMatch(l)).toList();
    expect(cmds.length, 6); // start + 5 lines (the last one closes it)
    expect(cmds.skip(1).every((c) => c.startsWith('G1X')), isTrue);
    expect(cmds.last, cmds.first.replaceFirst('G', 'G1'));
    expect(lines.where((l) => l == ';LATTRIB=0').length, cmds.length);
    final ring = SagReader.parse(s)!.contours().single;
    expect(_area(ring), greaterThan(0)); // counter-clockwise, like the G3 circle
    expect(ring.first.x, closeTo(ring.last.x, 1e-9));
    expect(ring.first.y, closeTo(ring.last.y, 1e-9));
    expect(_area(ring), closeTo(100 * 50 - 20 * 20 / 2, 1e-6));
  });

  test('o mesmo contorno em qualquer sentido sai igual (anti-horário)', () {
    final a = SagWriter.write(shape, rectWidth: 1, rectHeight: 1);
    final b = SagWriter.write(shape.reversed.toList(), rectWidth: 1, rectHeight: 1);
    expect(a, b);
  });

  test('pontos a mais numa reta somem: uma linha só', () {
    final dense = [
      for (var x = 0.0; x < 400; x += 1) Point2D(x, 0),
      for (var y = 0.0; y < 200; y += 1) Point2D(400, y),
      for (var x = 400.0; x > 0; x -= 1) Point2D(x, 200),
      for (var y = 200.0; y > 0; y -= 1) Point2D(0, y),
    ];
    final s = SagWriter.write(dense, rectWidth: 1, rectHeight: 1);
    final prims = SagReader.parse(s)!.primitives;
    expect(prims.length, 5); // start + 4 edges
    expect(prims.skip(1).every((p) => p.kind == 1), isTrue);
  });

  test('círculo vira poucos arcos, não milhares de retas, e fica na medida', () {
    final c = _circle(500);
    final s = SagWriter.write(c, rectWidth: 1100, rectHeight: 1100, padMm: 50);
    final prims = SagReader.parse(s)!.primitives;
    expect(prims.where((p) => p.kind == 1).length, 0);
    expect(prims.length, lessThanOrEqualTo(8));
    // Every arc is counter-clockwise (G3) and has the circle's radius.
    for (final p in prims.where((p) => p.kind >= 2)) {
      expect(p.kind, 3);
      expect(p.r, closeTo(500, 0.2));
      expect(p.i, closeTo(550, 0.2));
      expect(p.j, closeTo(550, 0.2));
    }
    final ring = SagReader.parse(s)!.contours().single;
    for (final p in c) {
      expect(
        _distToRing(Point2D(p.x + 50, 1000 - p.y + 50), ring),
        lessThan(0.2),
      );
    }
  });

  test('retângulo de cantos arredondados: 4 retas e 4 arcos, dentro de 0,2 mm', () {
    const w = 600.0, h = 400.0, r = 50.0;
    final pts = _roundedRect(w, h, r);
    final s = SagWriter.write(pts, rectWidth: 700, rectHeight: 500, padMm: 50);
    final prims = SagReader.parse(s)!.primitives;
    final lines = prims.where((p) => p.kind == 1).length;
    final arcs = prims.where((p) => p.kind >= 2).length;
    expect(lines, inInclusiveRange(4, 5));
    expect(arcs, inInclusiveRange(4, 8));
    expect(prims.length, lessThan(20));
    final ring = SagReader.parse(s)!.contours().single;
    final maxY = pts.map((p) => p.y).reduce(max);
    final minX = pts.map((p) => p.x).reduce(min);
    for (final p in pts) {
      expect(
        _distToRing(Point2D(p.x - minX + 50, maxY - p.y + 50), ring),
        lessThan(0.2),
      );
    }
    expect(_area(ring), closeTo(w * h - (4 - pi) * r * r, 20));
  });

  test('canto reto não vira arco por engano (3 pontos sempre cabem num círculo)', () {
    final s = SagWriter.write(
      [
        const Point2D(0, 0),
        const Point2D(30, 0),
        const Point2D(30, 30),
        const Point2D(0, 30),
      ],
      rectWidth: 1,
      rectHeight: 1,
    );
    expect(SagReader.parse(s)!.primitives.every((p) => p.kind <= 1), isTrue);
  });

  test('forma com curva num lado só: reta + reta + arco + reta', () {
    // A 600 x 300 piece whose right side bulges (a circular arc, R=400).
    const r = 400.0;
    final top = <Point2D>[for (var x = 0.0; x <= 600; x += 1) Point2D(x, 0)];
    final startAng = -asin(150 / r), endAng = asin(150 / r);
    final n = (r * (endAng - startAng) / 2).ceil();
    final cx = 600 - r * cos(startAng);
    final bulge = [
      for (var k = 1; k < n; k++)
        Point2D(
          cx + r * cos(startAng + (endAng - startAng) * k / n),
          150 + r * sin(startAng + (endAng - startAng) * k / n),
        ),
    ];
    final bottom = <Point2D>[
      for (var x = 600.0; x >= 0; x -= 1) Point2D(x, 300),
    ];
    final left = <Point2D>[for (var y = 300.0; y > 0; y -= 1) Point2D(0, y)];
    final pts = [...top, ...bulge, ...bottom, ...left];
    final prims = SagReader.parse(
      SagWriter.write(pts, rectWidth: 1, rectHeight: 1),
    )!.primitives;
    expect(prims.where((p) => p.kind >= 2).length, greaterThanOrEqualTo(1));
    expect(prims.length, lessThan(12));
  });

  test('contorno inválido é recusado ao escrever', () {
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

  test('conferência do contorno: laço e tamanho', () {
    expect(SagWriter.problems(shape), isEmpty);
    final bow = [
      const Point2D(0, 0),
      const Point2D(100, 100),
      const Point2D(100, 0),
      const Point2D(0, 100),
    ];
    expect(SagWriter.problems(bow).join(' '), contains('se cruza'));
    final tiny = [
      const Point2D(0, 0),
      const Point2D(5, 0),
      const Point2D(5, 5),
    ];
    expect(SagWriter.problems(tiny).join(' '), contains('pequeno'));
    expect(SagWriter.problems(shape.take(2).toList()), isNotEmpty);
  });

  test('código do arquivo: 8 caracteres hexadecimais, muda a cada segundo', () {
    final a = SagWriter.newCode(DateTime.utc(2026, 12, 1, 12));
    final b = SagWriter.newCode(DateTime.utc(2026, 12, 1, 12, 0, 1));
    expect(a, matches(RegExp(r'^[0-9A-F]{8}$')));
    expect(b, matches(RegExp(r'^[0-9A-F]{8}$')));
    expect(a, isNot(b));
    expect(SagWriter.newCode(), matches(RegExp(r'^[0-9A-F]{8}$')));
  });

  test('leitor lê os arcos e o círculo do .sag da loja (00050AF0)', () {
    const circle =
        '  1054.000 1054.000\r\n;GEOMETRYSECTION\r\n;LATTRIB=0\r\n'
        ';ORIGINALGROUPID=-1\r\nGX1031.000000Y529.000000\r\n;LATTRIB=0\r\n'
        ';ORIGINALGROUPID=-1\r\n'
        'G3X1031.000000Y529.000000I529.000000J529.000000R502.000000\r\n'
        ';ENDGEOMETRYSECTION\r\n;END\r\n';
    final r = SagReader.parse(circle)!;
    expect(r.width, 1054);
    final c = r.contours().single;
    expect(_area(c), closeTo(pi * 502 * 502, 80)); // a whole circle, CCW
    expect(SagReader.parse('qualquer coisa'), isNull);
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

  // Reading back a point set through write/parse keeps the round trip honest
  // for the helper used above.
  test('ida e volta de um polígono simples', () {
    final back = _roundTrip(shape, pad: 10);
    expect(back.length, 6);
  });

  test('octógono pequeno continua octógono (cantos não viram arco)', () {
    // Lado de 30 mm: os 8 cantos ficam todos num círculo, mas entre eles a
    // peça é reta. Um arco por esses cantos sairia até ~3 mm para fora.
    const rc = 30 / (2 * 0.38268343236508984); // raio do círculo dos cantos
    final oct = [
      for (var k = 0; k < 8; k++)
        Point2D(
          100 + rc * cos(pi / 8 + k * pi / 4),
          100 + rc * sin(pi / 8 + k * pi / 4),
        ),
    ];
    final s = SagWriter.write(oct, rectWidth: 200, rectHeight: 200);
    final prims = SagReader.parse(s)!.primitives;
    expect(prims.where((p) => p.kind >= 2), isEmpty);
    final ring = SagReader.parse(s)!.contours().single;
    final minX = oct.map((p) => p.x).reduce(min);
    final maxY = oct.map((p) => p.y).reduce(max);
    final edge = <Point2D>[...oct.map((p) => Point2D(p.x - minX, maxY - p.y))];
    edge.add(edge.first);
    for (final p in ring) {
      expect(_distToRing(p, edge), lessThan(0.2));
    }
  });
}
