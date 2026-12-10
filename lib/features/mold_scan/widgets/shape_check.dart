import 'package:flutter/material.dart';

import '../services/homography.dart';
import '../services/sag_writer.dart';
import '../services/size_check.dart';

/// Checks the outline before it goes to the cutting table and, if something
/// looks wrong (it crosses itself, it is tiny, its edges are wavy), says what
/// and asks whether to go on. [extra]: more problems found by the caller
/// (e.g. the holes). True: nothing wrong, or the user went on.
Future<bool> confirmShape(
  BuildContext context,
  List<Point2D> contour, {
  double? expectedW,
  double? expectedH,
  List<String> extra = const [],
}) async {
  final problems = [
    ...extra,
    ...SagWriter.problems(contour),
    if (contour.length >= 3)
      if (SizeCheck.problem(
        w: contour.map((p) => p.x).reduce((a, b) => a > b ? a : b) -
            contour.map((p) => p.x).reduce((a, b) => a < b ? a : b),
        h: contour.map((p) => p.y).reduce((a, b) => a > b ? a : b) -
            contour.map((p) => p.y).reduce((a, b) => a < b ? a : b),
        expW: expectedW,
        expH: expectedH,
      ) case final String s)
        s,
  ];
  if (problems.isEmpty) return true;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Confira o contorno antes de cortar'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [for (final p in problems) Text('• $p\n')],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Voltar'),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Usar assim mesmo'),
        ),
      ],
    ),
  );
  return go == true;
}
