import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_vidros_app/features/mold_scan/services/mask_ops.dart';

Uint8List maskOf(int w, int h, bool Function(int x, int y) on) =>
    Uint8List.fromList([
      for (var y = 0; y < h; y++)
        for (var x = 0; x < w; x++) on(x, y) ? 1 : 0,
    ]);

int count(Uint8List m) => m.fold(0, (a, b) => a + b);

void main() {
  const w = 20, h = 20;

  test(
    'boxMorph: dilatar um pixel dá um quadrado 3x3 e erodar volta ao pixel',
    () {
      final one = maskOf(w, h, (x, y) => x == 10 && y == 10);
      final grown = boxMorph(one, w, h, 1, erode: false);
      expect(count(grown), 9);
      expect(boxMorph(grown, w, h, 1, erode: true), one);
    },
  );

  test(
    'closeGaps: fecha um sulco fino entre dois blocos e mantém as bordas retas',
    () {
      // Two 8x8 blocks with a 2px groove between them.
      final blocks = maskOf(
        w,
        h,
        (x, y) =>
            y >= 6 && y < 14 && ((x >= 2 && x < 10) || (x >= 12 && x < 18)),
      );
      final closed = closeGaps(blocks, w, h, 2);
      expect(closed[10 * w + 10], 1, reason: 'sulco preenchido');
      expect(closed[10 * w + 11], 1);
      expect(closed[10 * w + 1], 0, reason: 'borda externa não cresceu');
      expect(closed[5 * w + 5], 0);
      expect(count(closed), 16 * 8);
    },
  );

  test(
    'dropSlivers: tira uma faixa fina colada na peça e preserva os cantos',
    () {
      // 10x10 piece with a 1px-thick tail running away from it.
      final piece = maskOf(
        w,
        h,
        (x, y) =>
            (x >= 4 && x < 14 && y >= 4 && y < 14) ||
            (y == 8 && x >= 14 && x < 19),
      );
      dropSlivers(piece, w, h, 2);
      expect(piece[8 * w + 18], 0, reason: 'ponta da faixa removida');
      expect(piece[4 * w + 4], 1, reason: 'canto da peça mantido');
      expect(piece[13 * w + 13], 1);
    },
  );

  test('labelLargest: escolhe o maior bloco, não o primeiro', () {
    final mask = maskOf(
      w,
      h,
      (x, y) => (x < 3 && y < 3) || (x >= 8 && x < 16 && y >= 8 && y < 16),
    );
    final r = labelLargest(mask, w, h);
    expect(r.bestCount, 64);
    expect(r.labels[10 * w + 10], r.bestLabel);
    expect(r.labels[1 * w + 1], isNot(r.bestLabel));
  });

  test('labelLargest: sem nada na máscara, bestCount é 0', () {
    expect(labelLargest(Uint8List(w * h), w, h).bestCount, 0);
  });

  test(
    'fillEnclosed: fecha buraco e mordida cercados, mantém reentrância aberta',
    () {
      const W = 60, H = 60;
      final m = Uint8List(W * H);
      void rect(int x0, int x1, int y0, int y1, int v) {
        for (var y = y0; y <= y1; y++) {
          for (var x = x0; x <= x1; x++) {
            m[y * W + x] = v;
          }
        }
      }

      rect(5, 54, 5, 54, 1); // peça
      rect(20, 25, 20, 25, 0); // mancha interna (buraco)
      rect(
        5,
        30,
        40,
        42,
        0,
      ); // mordida vindo da borda esquerda, cercada em cima/baixo/direita só
      rect(
        25,
        34,
        5,
        15,
        0,
      ); // reentrância aberta para cima (como o vão de um coração)
      final out = fillEnclosed(m, W, H, 20);
      expect(out[22 * W + 22], 1, reason: 'buraco interno preenchido');
      expect(out[10 * W + 30], 0, reason: 'reentrância aberta continua aberta');
      expect(
        out[41 * W + 6],
        0,
        reason: 'mordida aberta para fora não é inventada',
      );
      expect(out[41 * W + 20], 0);
      expect(out[2 * W + 2], 0, reason: 'fora da peça continua fora');
    },
  );

  test('fillEnclosed com maxMouth: mancha que vaza por fresta fecha, rasgo girado não', () {
    const W = 200, H = 200;
    final m = Uint8List(W * H);
    for (var y = 20; y < 180; y++) {
      for (var x = 20; x < 180; x++) {
        m[y * W + x] = 1;
      }
    }
    // Mancha 30 x 30 no meio de cima, vazando para fora por uma fresta
    // diagonal de 2 px (aberta para cima e para a direita).
    for (var y = 40; y < 70; y++) {
      for (var x = 60; x < 90; x++) {
        m[y * W + x] = 0;
      }
    }
    for (var k = 0; k < 25; k++) {
      for (var t = 0; t < 2; t++) {
        m[(40 - k) * W + 89 + k + t] = 0;
      }
    }
    // Rasgo de 20 px de largura a 45°, vindo do canto de baixo à direita.
    for (var y = 100; y < 180; y++) {
      for (var x = 100; x < 180; x++) {
        if (((x - y)).abs() <= 10) m[y * W + x] = 0;
      }
    }
    final out = fillEnclosed(m, W, H, 60, maxMouth: 8);
    expect(out[55 * W + 75], 1, reason: 'mancha que vaza pela fresta fecha');
    expect(out[130 * W + 130], 0, reason: 'rasgo girado continua aberto');
    expect(out[150 * W + 150], 0);
    // Sem o limite, o rasgo girado era preenchido (o defeito).
    expect(fillEnclosed(m, W, H, 60)[130 * W + 130], 1);
  });

  test('fillHoles: mancha cercada por borda fina vira peça; reentrância aberta não', () {
    const W = 40, H = 40;
    final m = Uint8List(W * H);
    for (var y = 5; y < 35; y++) {
      for (var x = 5; x < 35; x++) {
        final edge = x == 5 || x == 34 || y == 5 || y == 34; // borda de 1 px
        m[y * W + x] = edge ? 1 : 0;
      }
    }
    for (var y = 0; y < 20; y++) {
      m[y * W + 20] = 0; // abre a borda de cima num ponto: vira reentrância
    }
    m[5 * W + 20] = 0;
    final closed = fillHoles(m, W, H);
    expect(closed[20 * W + 20], 0, reason: 'aberta para fora: continua fundo');
    m[5 * W + 20] = 1;
    final sealed = fillHoles(m, W, H);
    expect(sealed[20 * W + 20], 1, reason: 'cercada: vira peça');
    expect(sealed[2 * W + 2], 0);
  });
}
