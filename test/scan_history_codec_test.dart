import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/hole_detector.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/services/scan_history_codec.dart';

ScanRecord _rec(String id, {double w = 610}) => ScanRecord(
  id: id,
  date: DateTime(2026, 11, 24, 2, 11),
  name: 'Molde $id',
  outline: MoldOutline([
    const Point2D(0, 0),
    Point2D(w, 0),
    Point2D(w, 500),
    const Point2D(0, 500),
  ]),
  thumbJpegBase64: 'AAAA',
  note: 'trena',
);

void main() {
  test('ida e volta preserva data, nome, medida e miniatura', () {
    final back = ScanHistoryCodec.decode(
      ScanHistoryCodec.encode([_rec('1'), _rec('2', w: 700)]),
    )!;
    expect(back.length, 2);
    expect(back[0].name, 'Molde 1');
    expect(back[0].date, DateTime(2026, 11, 24, 2, 11));
    expect(back[1].outline.width, closeTo(700, 1e-9));
    expect(back[0].thumbJpegBase64, 'AAAA');
  });

  test('registro corrompido é pulado sem perder os outros', () {
    final good = ScanHistoryCodec.encode([_rec('ok')]);
    final raw = good.replaceFirst(
      '[{',
      '[{"id":"x","date":1,"pts":[[1,"NaN"],[2,2],[3,3]]},{"id":5},{',
    );
    final back = ScanHistoryCodec.decode(raw)!;
    expect(back.map((r) => r.id), ['ok']);
  });

  test(
    'texto que não é lista devolve null (para não sobrescrever às cegas)',
    () {
      expect(ScanHistoryCodec.decode('{"a":1}'), isNull);
      expect(ScanHistoryCodec.decode('não é json'), isNull);
    },
  );

  test('guarda no máximo 40 digitalizações', () {
    final many = [for (var i = 0; i < 60; i++) _rec('$i')];
    expect(
      ScanHistoryCodec.decode(ScanHistoryCodec.encode(many))!.length,
      ScanHistoryCodec.maxRecords,
    );
  });

  test('data fora do intervalo pula só aquele registro (antes perdia o histórico inteiro)', () {
    final raw = ScanHistoryCodec.encode([_rec('1'), _rec('2')]);
    // DateTime aceita no máximo 8,64e15 ms; acima disso lança RangeError.
    final bad = raw.replaceFirst(
      RegExp(r'"date":\d+'),
      '"date":99999999999999999',
    );
    final back = ScanHistoryCodec.decode(bad);
    expect(back, isNotNull);
    expect(back!.map((r) => r.id), ['2']);
  });

  test('furos vão e voltam do histórico', () {
    final r = ScanRecord(
      id: '9',
      date: DateTime(2026, 12, 7),
      name: 'Pia',
      outline: MoldOutline(
        const [
          Point2D(0, 0),
          Point2D(900, 0),
          Point2D(900, 500),
          Point2D(0, 500),
        ],
        holes: [const Hole(450, 250, 17.5).polygon()],
      ),
    );
    final back = ScanHistoryCodec.decode(ScanHistoryCodec.encode([r]))!.single;
    final h = Hole.fromPolygon(back.outline.holes.single);
    expect(h.x, closeTo(450, 0.01));
    expect(h.diameter, closeTo(35, 0.01));
  });
}
