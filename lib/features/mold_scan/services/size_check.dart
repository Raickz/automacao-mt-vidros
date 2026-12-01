import 'number_input.dart';

/// Compares the size measured from the photo with the size written in the
/// sales order (the label on the mold), when the seller typed it: the
/// strongest check against a wrong scale (markers moved, a typed distance
/// that is off) or a mold not flat on the markers' plane.
class SizeCheck {
  /// Parses a typed size in mm ("800", "1.760", "1760,5"); null if empty or
  /// not a number above 10 mm.
  static double? parse(String text) {
    var t = text.trim();
    // "1.760" is one thousand seven hundred and sixty in Brazil.
    if (RegExp(r'^\d{1,3}(\.\d{3})+$').hasMatch(t)) t = t.replaceAll('.', '');
    final v = parseDecimal(t);
    return v != null && v >= 10 && v <= 10000 ? v : null;
  }

  /// What is off between the measured [w] x [h] (mm, any orientation) and the
  /// ordered [expW] x [expH], or null when they agree or nothing was typed.
  /// Allowed: 1% or 8 mm, whichever is larger, on each side.
  static String? problem({
    required double w,
    required double h,
    required double? expW,
    required double? expH,
  }) {
    if (expW == null || expH == null) return null;
    final m = [w, h]..sort();
    final e = [expW, expH]..sort();
    String mm(double v) => v.toStringAsFixed(0);
    String pct(double got, double want) {
      final p = (got - want) / want * 100;
      return '${p >= 0 ? '+' : '−'}${p.abs().toStringAsFixed(1).replaceAll('.', ',')}%';
    }

    var off = false;
    for (var i = 0; i < 2; i++) {
      final tol = e[i] * 0.01 > 8 ? e[i] * 0.01 : 8.0;
      if ((m[i] - e[i]).abs() > tol) off = true;
    }
    if (!off) return null;
    return 'Pelo pedido a peça mede ${mm(e[1])} × ${mm(e[0])} mm, mas a foto '
        'deu ${mm(m[1])} × ${mm(m[0])} mm (${pct(m[1], e[1])} e '
        '${pct(m[0], e[0])}). Confira a distância entre os marcadores em '
        '"Escala", se os QR estão colados retos e se o molde está no mesmo '
        'plano deles.';
  }
}
