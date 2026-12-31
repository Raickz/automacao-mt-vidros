/// Reads a number typed by the user: comma or dot decimals, spaces around
/// ignored. Null when it is not a finite number — `double.tryParse` alone
/// accepts "NaN" and "Infinity", which slip past every `< min` / `> max`
/// check (all comparisons with NaN are false) and end up as NaN
/// coordinates in the DXF or as a crash.
double? parseDecimal(String text) {
  final v = double.tryParse(text.trim().replaceAll(',', '.'));
  return v != null && v.isFinite ? v : null;
}

/// Reads a price or a count typed the Brazilian way: "1.200" is one
/// thousand two hundred (not 1,2), "1.200,50" is 1200.5, and "R$" and
/// spaces are ignored. [parseDecimal] alone read "1.200" as 1.2 and gave up
/// on "1.200,50", so a R$ 1.200/m² glass was quoted at R$ 1,20 or left out
/// of the quote without a word. Null when it is not a finite number.
double? parseMoney(String text) {
  var t = text.trim().replaceFirst(RegExp(r'^R\$\s*'), '').replaceAll(' ', '');
  if (t.contains(',')) {
    // Comma is the decimal mark; dots before it can only be thousands.
    if (!RegExp(r'^-?\d{1,3}(\.\d{3})*,\d*$|^-?\d+,\d*$').hasMatch(t)) {
      return null;
    }
    t = t.replaceAll('.', '');
  } else if (RegExp(r'^-?\d{1,3}(\.\d{3})+$').hasMatch(t)) {
    t = t.replaceAll('.', '');
  }
  return parseDecimal(t);
}

/// A whole quantity typed by the user ("2", "1.000", "3,0"); null when it is
/// not a whole number.
int? parseQuantity(String text) {
  final v = parseMoney(text);
  if (v == null || v != v.roundToDouble() || v.abs() > 1e9) return null;
  return v.toInt();
}
