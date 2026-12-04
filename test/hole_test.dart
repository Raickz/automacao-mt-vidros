import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mt_vidros_app/features/mold_scan/services/dxf_writer.dart';
import 'package:mt_vidros_app/features/mold_scan/services/hole_detector.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_reader.dart';
import 'package:mt_vidros_app/features/mold_scan/services/sag_writer.dart';
import 'package:mt_vidros_app/features/queue/table_job.dart';

/// A wood-coloured 400x300 board with a rectangle mold and marker rings.
img.Image _board({List<(int, int, int)> rings = const [], bool scribble = false}) {
  final im = img.Image(width: 400, height: 300);
  img.fill(im, color: img.ColorRgb8(235, 235, 235));
  img.fillRect(
    im,
    x1: 20,
    y1: 20,
    x2: 380,
    y2: 280,
    color: img.ColorRgb8(200, 160, 110),
  );
  for (final (x, y, r) in rings) {
    img.drawCircle(im, x: x, y: y, radius: r, color: img.ColorRgb8(15, 15, 15));
    img.drawCircle(im, x: x, y: y, radius: r + 1, color: img.ColorRgb8(15, 15, 15));
  }
  if (scribble) {
    // an open stroke, like handwriting: not a ring
    for (var i = 0; i < 60; i++) {
      img.drawPixel(im, 250 + i, 60 + (i ~/ 3), img.ColorRgb8(10, 10, 10));
      img.drawPixel(im, 250 + i, 61 + (i ~/ 3), img.ColorRgb8(10, 10, 10));
    }
  }
  return im;
}

final _mold = [
  Point2D(20, 20),
  Point2D(380, 20),
  Point2D(380, 280),
  Point2D(20, 280),
];

double _ext(List<Point2D> c) {
  final xs = c.map((p) => p.x), ys = c.map((p) => p.y);
  return (xs.reduce(max) - xs.reduce(min)) * (ys.reduce(max) - ys.reduce(min));
}

void main() {
  test('finds ring marks, ignores handwriting and the mold edge', () {
    final holes = HoleDetector.detect(
      image: _board(rings: [(120, 150, 30), (300, 200, 14)], scribble: true),
      contourMm: _mold,
    );
    expect(holes.length, 2);
    expect(holes[0].x, closeTo(120.5, 1.5));
    expect(holes[0].y, closeTo(150.5, 1.5));
    expect(holes[0].r, closeTo(30.5, 1.5));
    expect(holes[1].r, closeTo(14.5, 1.5));
  });

  test('no marks, no holes', () {
    expect(HoleDetector.detect(image: _board(), contourMm: _mold), isEmpty);
  });

  test('outline operations carry the holes along', () {
    final o = MoldOutline(_mold, holes: [Hole(100, 100, 20).polygon()]);
    for (final t in [
      o.normalized(),
      o.rotated90(),
      o.flippedHorizontally(),
      o.flippedVertically(),
      o.rotatedBy(0.1),
      o.resized(200, 150),
    ]) {
      expect(t.holes.length, 1);
      expect(Hole.fromPolygon(t.holes.first).r, greaterThan(0));
    }
    // a turn keeps the circle perfectly round
    expect(Hole.fromPolygon(o.rotatedBy(0.3).holes.first).r, closeTo(20, 0.2));
  });

  test('SAG and DXF carry the hole as a full circle', () {
    final hole = Hole(150, 120, 25);
    final sag = SagWriter.write(
      [Point2D(0, 0), Point2D(300, 0), Point2D(300, 200), Point2D(0, 200)],
      rectWidth: 400,
      rectHeight: 300,
      padMm: 50,
      holes: [hole.polygon()],
    );
    final shape = SagReader.parse(sag)!;
    final rings = shape.contours();
    expect(rings.length, 2);
    final small = rings.reduce((a, b) => _ext(a) < _ext(b) ? a : b);
    final c = Hole.fromPolygon(small);
    expect(c.r, closeTo(25, 0.3));
    expect(c.x, closeTo(200, 0.5)); // 150 + pad
    expect(c.y, closeTo(130, 0.5)); // 200 - 120 + pad (Y up)

    final dxf = DxfWriter.write(
      [Point2D(0, 0), Point2D(300, 0), Point2D(300, 200), Point2D(0, 200)],
      padMm: 50,
      holes: [hole.polygon()],
    );
    expect(dxf, contains('CIRCLE'));
    expect(DxfWriter.lineExtents(dxf), isNotNull);
  });

  test('queue check accepts a SAG with holes', () {
    final sag = SagWriter.write(
      [Point2D(0, 0), Point2D(300, 0), Point2D(300, 200), Point2D(0, 200)],
      rectWidth: 400,
      rectHeight: 300,
      padMm: 50,
      holes: [Hole(150, 100, 25).polygon()],
    );
    final m = QueuedMold(
      id: 'x',
      createdAt: DateTime(2026),
      seller: '',
      order: '1',
      client: 'c',
      reference: '',
      material: '',
      thicknessMm: null,
      widthMm: 300,
      heightMm: 200,
      rectWidth: 400,
      rectHeight: 300,
      photoPath: null,
      shapeCode: '6A3F1C20',
      status: MoldStatus.waiting,
    );
    expect(m.sagProblem(sag), isNull);
  });
}
