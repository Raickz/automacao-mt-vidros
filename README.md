# MT Vidros — Digitalizar molde

App da Marabá Temper. O vendedor coloca o molde do cliente (papelão, MDF, formato irregular) sobre o
quadro de referência, tira uma foto, e o app mede o contorno e gera um arquivo **DXF** (em milímetros)
para a mesa de corte CNC.

Roda como site (GitHub Pages, upload de foto), instalável na tela inicial como PWA: no iPhone, Safari →
Compartilhar → "Adicionar à Tela de Início"; no Android, menu do Chrome → "Instalar app". O código do app
Android (câmera ao vivo) continua no repositório, mas não é mais mantido; o workflow do APK é só manual.

## Acesso (um aparelho por usuário)

Exigência temporária da empresa: cada usuário só entra no aparelho em que foi ativado.

1. Na primeira abertura o app mostra **"Ativar este aparelho"** com um código (ex.: `K7QD-9XMA-PW3R`).
   O funcionário manda esse código ao administrador.
2. O administrador abre `gerar_ativacao.html` no computador dele (fora deste repositório, porque guarda a
   chave privada; nunca envie nem publique esse arquivo), digita código, nome, usuário, senha e validade, e
   manda a ativação gerada (texto que começa com `MTA1.`). A senha vai pessoalmente.
3. O funcionário cola a ativação e entra com usuário e senha. O login dura 12 h; depois de 5 senhas erradas
   o app espera cada vez mais (30 s até 15 min).

A ativação é assinada (ECDSA P-256) e só vale no aparelho do código. Funciona sem servidor e sem internet.
Para tirar o acesso antes do prazo, apague os dados do site no aparelho: ele ganha um código novo. Não é à
prova de quem altera o código do app; serve para impedir o uso em outro celular ou PC.

## Pedido e retângulo (WGglass / eCutter)

Digite o **Nº do pedido (WGglass)**. Ele vai no nome do arquivo (`Pedido130918_...dxf`), no DXF, no
relatório e na etiqueta. O app mostra o **retângulo para o pedido**: a medida do molde + **100 mm** (5 cm
em cada lado; a folga pode ser mudada). Esse retângulo é o que entra no WGglass, e o eCutter encaixa
na chapa. No DXF a origem 0,0 é o canto desse retângulo, então o molde cai dentro da reserva na mesa.

## Fila da mesa (vendedor → PC da mesa)

O botão **Enviar para a mesa** (resultado e editor) manda o **SAG** (com o código de 8 caracteres), o DXF,
a foto e os dados (pedido, cliente, referência, vendedor do login, retângulo) para uma fila na nuvem
(Supabase, região São Paulo). A aba **Mesa** lista os moldes: **baixar o SAG** (principal), baixar o DXF,
ver a foto e marcar como cortado, com um passo a passo até a mesa. Pedido e cliente são obrigatórios.

- Cada pessoa entra na fila com um e-mail e senha criados no painel do Supabase (cadastro aberto desligado).
  A chave `sb_publishable_…` no código é pública por desenho; quem decide o acesso são as regras do banco
  (`supabase/schema.sql`: tabela, regras de acesso e limites; **rodar de novo no SQL Editor a cada versão**).
- O app não apaga nada da fila; só cria moldes e muda o andamento (status, cortado em/por). Cada pessoa só
  grava fotos na própria pasta. Se o SQL novo ainda não foi rodado, o envio e a lista funcionam sem o SAG.

## Como usar

1. **Marcadores.** Gere o PDF dos 4 marcadores no app ("Baixar marcadores em PDF"). Imprima em A4, a
   **100%**, recorte na **linha tracejada** e cole um em cada canto do quadro, com a **borda do papel a
   50 mm das bordas** do quadro. Cada folha diz de que canto é.
2. **Escala (essencial para precisão).** Cole as folhas **lisas e bem coladas** (folha ondulada engana).
   Meça com a trena, uma vez, a distância **de fora a fora dos quadrados pretos** — da borda de fora de um
   quadrado preto até a borda de fora do outro, não da folha: os dois de cima para a horizontal, os dois da
   esquerda para a vertical — e digite em "Escala". Fica salvo no aparelho. A distância digitada sempre vale
   (o app só avisa se os QR discordarem mais de 3%, e só a ignora acima de 8%, quando foi medida de outro
   jeito). Sem ela, a escala sai do tamanho dos QR na foto: num teste real com folhas onduladas isso errou
   3,7% na horizontal (72,4 cm para um papelão de 70 cm); com a trena deu 69,8 cm. Confira também se a
   impressão saiu a 100%: o quadrado preto deve medir 18,0 cm.
3. **Foto.** O molde precisa estar **inteiro no mesmo plano dos QR**: deitado no chão com os 4 QR colados no
   chão em volta, ou encostado inteiro num quadro que tem os QR. Molde apoiado na parede com o pé afastado (ou
   sobre calço) não está no plano: a parte de baixo fica mais perto da câmera e sai maior (num teste real, 45 cm
   no topo viraram 48 cm embaixo). O app avisa quando o contorno alarga para um lado. Molde sobre o quadro, 2 a 3 m de distância, de frente, com os 4 marcadores inteiros na foto. Deixe o molde a pelo menos 2 cm das folhas dos QR: a área em volta de
   cada QR não é medida, e o pedaço do molde que entrar nela some do contorno (o app avisa).
   Use a foto original da câmera, não a enviada por WhatsApp. O molde deve ficar a pelo menos 5 cm das
   bordas do quadro e fora dos 4 cantos.
4. **Resultado.** Confira a linha rosa na prévia (ela deve acompanhar a borda externa do molde) e as
   medidas. Os quadrados brancos em volta dos QR são áreas que o app não mede; vermelho quer dizer que o
   molde entrou nele (refaça a foto com o molde mais afastado). Informe a **espessura do molde**: o topo de um molde grosso fica mais perto da câmera que o
   quadro e aparece maior (uma porta de 35 mm a 2,6 m aparece 2 cm maior). O app desconta isso. Baixe o DXF.
   Moldes de até 3 m cabem numa área de até 12 m² entre os QR (ex.: 3,4 × 2,0 m); use a foto de 12 MP inteira.
   Material, espessura e instruções de corte vão como comentários dentro do DXF e no nome do arquivo.

Se o app não achar os 4 marcadores, use **"Marcar os 4 marcadores à mão"**: arraste os pontos 1 a 4 para o
centro dos quadrados pretos (há uma lupa) e digite a distância entre os marcadores em "Escala". Na tela de
resultado, **Antes/Depois** alterna entre a foto original e a vista de cima com o contorno.

## Editor do molde

Abre por **"Ajustar medida, margem, PDF e orçamento"** (molde digitalizado) ou por um molde da **Biblioteca**:

- **Medida final**: largura e altura em mm, com proporção travada ou livre; girar 90°, espelhar, restaurar.
- **Bordas retas e curvas** (ligado para molde fotografado): troca as ondinhas e degraus da foto por retas e
  curvas lisas com cantos certos, sem mudar a medida; o "desvio aceito como reta" (2 a 15 mm) decide quando
  um lado ondulado vira reta.
- **Curva e margem**: polilinha ou spline; para molde digitalizado, suavizar (tira os degraus da foto) e
  simplificar (menos segmentos, até 0,3 mm de desvio); margem de corte positiva ou negativa (cada lado anda a
  margem inteira, cantos em esquadria; os furos ficam no lugar do molde).
- **Medir** (dois toques no desenho) e **grade de 10 cm**.
- **Orçamento rápido**: vidro por m² do retângulo (largura × altura) + borda por metro de linha de corte, ×
  quantidade. Os preços ficam salvos no aparelho.
- **Exportar**: DXF 1:1, SVG (com os furos), relatório de corte em PDF (desenho cotado com os furos, dados
  técnicos, orçamento; passa para outra página se as instruções forem longas) e
  etiqueta 100 × 60 mm com QR (código do serviço, nome, medida, material).

## Biblioteca

41 formas prontas geradas pelo app (código MT-001 em diante: círculos, ovais, pílulas, arcos, trapézios,
polígonos, coração, gota, escudo, orgânicos), com busca, filtros (altos, largos, redondos), favoritos e
**Meus** (moldes salvos). Favoritos, "Meus" e preços ficam no navegador deste aparelho: em outro aparelho ou
em janela privada começam vazios.

Antes de confiar em peças grandes, meça uma peça conhecida (por exemplo 50 × 30 cm) e compare com a trena.

## Desenvolvimento

**Velocidade (não regredir):**
- **Abertura:** `web/sw.js` guarda o app no aparelho, e da 2ª vez em diante ele abre do cache (o deploy grava a versão no `sw.js`). O motor gráfico fica num cache próprio, que só muda quando o Flutter muda. O PDF (`package:pdf`) é carregado sob demanda (`deferred`). As fontes estão reduzidas ao alfabeto latino e o logo foi otimizado.
- **Foto:** é decodificada pelo navegador (`mold_scan_service_web.dart`), não em Dart. O tamanho é checado pelo cabeçalho antes.
- **Laços pesados:** nunca dentro de função `async`. No dart2js os locais viram closure, e um laço de 8 milhões de passos levou 3 s em vez de 40 ms.
- **Refinamento por cor:** roda só numa janela em volta do molde.
- **Medir:** `flutter build web -t tool/bench_web.dart -o /tmp/bench`. Sirva a pasta com `test/real/fixtures/*.jpg` em `fixtures/` e leia o título da página. Referência num PC: piso 3,0 s e papelão 3,2 s.

```
flutter pub get
flutter analyze
flutter test        # inclui testes de ponta a ponta e de precisão com fotos sintéticas (~5 min)
flutter test --platform chrome test/web   # testes do editor (widget) no navegador
```

Todo PR para `main` roda analyze, testes e build (workflow `Deploy Web`); só o push em `main` publica o site
(o APK de debug só é gerado manualmente, workflow `Build APK`). Auditorias periódicas ficam em `docs/auditorias/`. A versão do Flutter é fixada nos dois workflows.

Código em `lib/features/mold_scan/`:

- `services/mold_scan_pipeline.dart` — foto → contorno: acha os 4 marcadores QR, corrige a perspectiva,
  mede o contorno do molde.
- `services/marker_scale.dart` — mede a escala pelos QR (centros dos padrões e bordas do quadrado preto).
- `services/camera_pose.dart` — estima onde a câmera estava e desconta a espessura do molde.
- `services/background_model.dart`, `mask_ops.dart`, `contour_extractor.dart` — cor do fundo, limpeza da
  máscara e traçado do contorno.
- `services/dxf_writer.dart` — escreve o DXF (um `LINE` por segmento, eixo Y já invertido).
- `services/mold_board_pdf_builder.dart` — PDF dos marcadores.
- `services/mold_outline.dart` — operações no contorno (redimensionar, girar, espelhar, spline, margem).
- `services/mold_catalog.dart`, `mold_store.dart` — formas da biblioteca e moldes salvos (localStorage).
- `services/cut_report_pdf_builder.dart`, `quote.dart`, `svg_writer.dart` — relatório, etiqueta, orçamento, SVG.
- `widgets/mold_editor.dart`, `widgets/corner_picker.dart` — editor do molde e calibração manual.
- `screens/`, `widgets/`, `theme/` — telas (web e Android) e visual.

## Não verificado

O DXF foi lido com a biblioteca `ezdxf`, mas ainda não foi aberto no software de CAM da loja. A distorção
da lente do celular não é corrigida, e a distância da câmera (para descontar a espessura) assume a lente
principal do celular: com lente ultra-wide ou zoom o desconto sai menos exato.

## Arquivo SAG (principal para a mesa)

O arquivo principal é o `.sag`: a forma que o WGglass/eCutter/Edit-Way usam (pasta
`C:\trajetoria CNC\SHAPE`, no PC do eCutter). É texto: o retângulo do pedido no cabeçalho e o contorno
como o CAD desenha, **reta longa = uma linha (`G1`) e curva = arco (`G2`/`G3`)**, a 0,03 mm (retas) e
0,12 mm (arcos) do contorno medido, anti-horário, fechando no ponto inicial. O cabeçalho é idêntico ao
de um `.sag` real da loja (teste local com `SAG_SAMPLE`), e `SagReader` lê o arquivo de volta nos testes.

- **Nome de 8 caracteres hexadecimais** (como `00050AF0`): é o que se digita no campo "Forma" da peça no
  eCutter. O `.r01` guarda só 8 caracteres, então nome longo é cortado e a forma se perde.
- **Caminho testado na loja:** app → `.sag` na pasta `SHAPE` → código no campo "Forma" → **Transmitir**
  (não "Salvar": o `.optsln` o Edit-Way não abre) → `.r01` → Edit-Way. O desenho chegou à mesa.
- Antes de baixar ou enviar, o app confere o contorno (se cruza, se é minúsculo, se as bordas estão
  onduladas) e pergunta se quer seguir. Na fila, o SAG baixado é conferido contra as medidas do pedido.
- As bordas quase retas (até 2°) ficam exatamente na horizontal/vertical; se a foto deixa as bordas onduladas,
  o editor alarga o "desvio aceito como reta" (5 → 10/15 mm) sozinho. Calombo curto para fora numa borda reta
  (sombra do piso) é absorvido; recorte para dentro nunca é apagado.
- **Ainda não foi cortado numa mesa de verdade**: testar primeiro num vidro de sobra.

## Furos marcados no molde

Anéis feitos com caneta preta no MDF ou papelão (furo de torneira, de cuba) são
reconhecidos sozinhos na foto: só vale anel inteiro e redondo, com nada escuro
dentro e todo sobre o molde. Letra, números e sombra são ignorados. Cada furo
aparece em "Furos encontrados" com o diâmetro e uma caixa para desmarcar. Vai
para o SAG (círculo completo, `G3` com raio) e para o DXF (`CIRCLE`, camada
`FUROS`) como círculo perfeito, com o diâmetro médio do anel. Furos em curva
aberta (dobradiça) ainda não são reconhecidos.

### Editar furos e esticar um lado (editor)

- Reconhece também anel de caneta vermelha (mesmo com número escrito encostado) e furo já
  furado no molde (mancha preta redonda): vale o furo, não o anel. Pode errar um furo mal
  furado: corrija no editor.
- **Furos**: toque no furo e arraste, ou digite X, Y e Ø (6 a 35 mm em botões); adicionar e apagar.
  O diâmetro é o da broca e não muda quando a medida da peça muda.
- **Esticar um lado**: escolha esquerda, direita, cima ou baixo e digite quantos cm (negativo
  encurta). Só a metade daquele lado anda; cantos, curvas e furos dela vão junto.
- **Conferência antes de cortar**: ao baixar DXF/SAG ou enviar para a mesa, avisa furo fora da peça,
  cortando a borda ou encostado em outro; com a espessura digitada, avisa também o usual do temperado
  (furo de pelo menos a espessura e 2x a espessura de vidro até a borda e entre furos).
