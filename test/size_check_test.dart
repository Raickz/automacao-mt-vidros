import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/size_check.dart';

void main() {
  test('lê a medida digitada em mm', () {
    expect(SizeCheck.parse('800'), 800);
    expect(SizeCheck.parse('1760,5'), 1760.5);
    expect(SizeCheck.parse(' 1.760 '), 1760); // thousands separator
    expect(SizeCheck.parse('1.5'), isNull); // 1.5 mm is not a piece
    expect(SizeCheck.parse(''), isNull);
    expect(SizeCheck.parse('abc'), isNull);
    expect(SizeCheck.parse('5'), isNull); // below 10 mm
    expect(SizeCheck.parse('999999'), isNull);
  });

  test('o caso da etiqueta 800 x 1760 contra 777,7 x 1680,7: avisa', () {
    final p = SizeCheck.problem(w: 1680.7, h: 777.7, expW: 800, expH: 1760);
    expect(p, isNotNull);
    expect(p, contains('1760 × 800'));
    expect(p, contains('1681 × 778'));
    expect(p, contains('−4,5%'));
    expect(p, contains('−2,8%'));
  });

  test('dentro de 1% ou 8 mm: passa, em qualquer orientação', () {
    expect(SizeCheck.problem(w: 1755, h: 797, expW: 800, expH: 1760), isNull);
    expect(SizeCheck.problem(w: 797, h: 1755, expW: 800, expH: 1760), isNull);
    expect(SizeCheck.problem(w: 1760, h: 800, expW: 1760, expH: 800), isNull);
    // Small piece: 8 mm of tolerance, not 1%.
    expect(SizeCheck.problem(w: 305, h: 205, expW: 300, expH: 200), isNull);
    expect(SizeCheck.problem(w: 310, h: 205, expW: 300, expH: 200), isNotNull);
  });

  test('sem medida do pedido, não confere nada', () {
    expect(SizeCheck.problem(w: 1, h: 1, expW: null, expH: 800), isNull);
    expect(SizeCheck.problem(w: 1, h: 1, expW: 800, expH: null), isNull);
  });
}
