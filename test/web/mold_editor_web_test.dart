// Testes do editor de verdade (o widget), no navegador: o editor usa o
// localStorage (package:web) e não carrega na VM.
//   flutter test --platform chrome test/web
@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/hole_detector.dart';
import 'package:mt_vidros_app/features/mold_scan/services/homography.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mold_outline.dart';
import 'package:mt_vidros_app/features/mold_scan/widgets/mold_editor.dart';

/// Contorno de foto de um retângulo 700 x 250 com degraus de pixel (dentes de
/// 1,5 mm para fora a cada 4 mm) e um furo Ø 20 com centro a 61,5 mm das
/// pontas dos dentes (60 mm do meio do degrau).
MoldOutline traced() {
  final pts = <Point2D>[];
  double s(double v) => v % 4 == 0 ? 1.5 : 0;
  for (var x = 0.0; x < 700; x += 2) {
    pts.add(Point2D(x, -s(x)));
  }
  for (var y = 0.0; y < 250; y += 2) {
    pts.add(Point2D(700 + s(y), y));
  }
  for (var x = 700.0; x > 0; x -= 2) {
    pts.add(Point2D(x, 250 + s(x)));
  }
  for (var y = 250.0; y > 0; y -= 2) {
    pts.add(Point2D(-s(y), y));
  }
  return MoldOutline(pts, holes: [Hole(60, 60, 10).polygon()]).normalized();
}

Future<void> openEditor(WidgetTester t) async {
  t.view.physicalSize = const Size(1200, 3000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MoldEditor(
            fromScan: true,
            original: traced,
            initialName: 'teste',
            onBack: () {},
          ),
        ),
      ),
    ),
  );
  await t.pump();
  await t.tap(find.textContaining('Furo 1'));
  await t.pump();
}

String field(WidgetTester t, String label) => t
    .widgetList<TextField>(find.byType(TextField))
    .firstWhere((f) => f.decoration?.labelText == label)
    .controller!
    .text;

void main() {
  testWidgets('furo medido da borda ajustada, não do degrau da foto', (t) async {
    await openEditor(t);
    // As retas ajustadas ficam ~0,7 mm para dentro das pontas dos dentes: o
    // furo está a 60,8 mm da borda do vidro. Antes o editor mostrava (e
    // cortava) 61,4.
    expect(field(t, 'Da borda esquerda (mm)'), '60,8');
    expect(field(t, 'Da borda de cima (mm)'), '60,8');
  });

  testWidgets('digitar a distância não troca a borda no meio da digitação', (
    t,
  ) async {
    await openEditor(t);
    final f = find.widgetWithText(TextField, 'Da borda esquerda (mm)');
    await t.enterText(f, '500');
    await t.pump();
    // passou do meio da peça (350 mm), mas o campo continua sendo o da
    // esquerda, com o que foi digitado
    expect(find.widgetWithText(TextField, 'Da borda direita (mm)'), findsNothing);
    expect(field(t, 'Da borda esquerda (mm)'), '500');
    expect(find.textContaining('esquerda 500 '), findsOneWidget);
  });

  testWidgets('girar e espelhar levam o furo junto', (t) async {
    await openEditor(t);
    await t.tap(find.text('Girar 90°'));
    await t.pump();
    // horário: o que estava a 60,8 da esquerda fica a 60,8 de cima, e o que
    // estava a 60,8 de cima fica a 60,8 da direita
    expect(field(t, 'Da borda direita (mm)'), '60,8');
    expect(field(t, 'Da borda de cima (mm)'), '60,8');
    await t.tap(find.text('Espelhar lados'));
    await t.pump();
    expect(field(t, 'Da borda esquerda (mm)'), '60,8');
    expect(field(t, 'Da borda de cima (mm)'), '60,8');
  });

  testWidgets('Spline (suave) não aumenta a peça da foto', (t) async {
    await openEditor(t);
    expect(find.text('701,5 mm'), findsOneWidget);
    expect(find.text('251,5 mm'), findsOneWidget);
    await t.tap(find.text('Spline (suave)'));
    await t.pump();
    // antes: a peça com bordas retas estufava ~25% (877 x 314 mm)
    expect(find.text('701,5 mm'), findsOneWidget);
    expect(find.text('251,5 mm'), findsOneWidget);
  });
}
