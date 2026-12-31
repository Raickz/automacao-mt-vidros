# Auditorias do app "Digitalizar molde"

Rotina automática (segunda e quinta) que audita o app — precisão da medição, segurança, desempenho e
qualidade —, corrige o que for erro confirmado (sempre com teste) e registra tudo aqui, um arquivo por
execução (`AAAA-MM-DD.md`). Cada execução trabalha numa branch `auditoria/AAAA-MM-DD` e abre um PR para
`main`; o merge só acontece com o CI do PR verde e a suíte completa rodada localmente.

## Pendências abertas

Consolidado de todas as auditorias. Atualize ao abrir ou fechar um item.

| Desde | Gravidade | Item | Onde |
|---|---|---|---|
| 2026-12-31 | Baixa (precisão) | Vão fechado como "mancha" só se a boca tiver até 25 mm: rasgo ou entalhe estreito (até ~25 mm de largura) com o molde girado ainda pode ser fechado. Rasgos de 40-60 mm girados agora medem certo. Conferir em foto real de molde com recorte colado girado. | `services/mask_ops.dart` (`fillEnclosed`) |
| 2026-12-28 | Informativo (precisão) | Molde que entra na área ignorada em volta de um QR (±117 mm do centro) perde esse pedaço do contorno: há aviso e, desde 2026-12-31, o quadrado fica vermelho na prévia, mas a peça não é recusada. Conferir o aviso em foto real. | `services/contour_extractor.dart`, `services/mold_scan_pipeline.dart` |
| 2026-12-24 | Informativo (precisão) | Borda posta na metade do contraste (antes 35%): conferir com a trena na próxima peça real, sobretudo foto pouco nítida. | `services/contour_extractor.dart` |
| 2026-12-21 | Informativo (desempenho) | Desconto de espessura agora usa grade mais fina (~0,3 s por cálculo na VM, guardado entre redesenhos); medir no navegador com molde de 3 m. | `services/camera_pose.dart` |
| 2026-12-10 | Informativo | Mancha escura redonda (nó, parafuso, tinta) vira furo "já furado"; furo já furado em fundo claro não é visto. Dependabot desligado no repositório (a rotina não alcança osv.dev nem o banco de avisos do GitHub). | `services/hole_detector.dart`, configurações do GitHub |
| 2026-12-07 | Baixa (precisão) | Molde redondo com um lado reto (meia-lua, mesa com corte reto) não vira mais círculo, mas a emenda reto/arco ainda sai até ~2,4 mm fora no meio do reto: reconhecer reto e arco exatos. | `services/mold_outline.dart` |
| 2026-12-07 | Informativo | Furo desenhado com duas linhas: fica o círculo de dentro, com aviso. Falta deixar o vendedor escolher. Desempenho da detecção de furos no celular não medido. | `services/hole_detector.dart` |
| 2026-12-03 | Média (peça trocada na mesa) | Código da forma (`.sag`) é a hora em segundos: dois celulares no mesmo segundo geram o mesmo código e na pasta SHAPE um arquivo apaga o outro. A fila já aponta o repetido; falta índice único em `codigo_forma` no banco + nova tentativa no app (precisa rodar o SQL de novo). | `services/sag_writer.dart`, `supabase/schema.sql` |
| 2026-11-30 | Média (segurança, decisão do dono) | Sessão e código do aparelho são texto no localStorage: quem copia uma ativação verdadeira e o código do aparelho para outro navegador e escreve a sessão à mão entra sem senha. Sem servidor não há como fechar; alternativa: abrir o app com o login do Supabase. | `lib/features/auth/` |
| 2026-11-30 | Informativo | Regras do banco da fila (`admin/banco_schema.sql`) ficam fora do repositório: conferir no Supabase que o RLS não deixa um usuário apagar ou reescrever moldes de outro. | Supabase |
| 2026-11-26 | Baixa (precisão) | O contorno bruto (tela de resultado e "Baixar DXF" direto) sai ~1 mm maior por lado nas retas por causa dos degraus de pixel (desde 2026-12-24 a borda em si está no lugar certo: 1002 × 602 para 1000 × 600; curvas na medida). O editor já usa as retas ajustadas. Falta decidir se o DXF direto passa a usá-las também. Desde o #10 o "Enviar para a mesa" da tela de resultado também manda o contorno bruto. | `services/contour_extractor.dart`, `screens/mold_scan_kit_screen_web.dart` |
| 2026-11-26 | Informativo | O `image_picker` redimensiona e recomprime a foto no navegador antes da checagem de 64 MP do app. Trocar só com teste em navegador (orientação da calibração manual). | `screens/mold_scan_kit_screen_web.dart` |
| 2026-11-24 | Média | O pipeline roda na thread da interface: a tela congela ~1-3 s em celular fraco (já ficou 2-2,6x mais rápido no #5). Avaliar Web Worker (o pipeline é Dart puro). | `services/mold_scan_service_web.dart` |
| 2026-11-24 | Processo | Conferir no início de cada execução se já existe branch `auditoria/<data>` ou PR aberto, e partir dele (feito em 2026-11-26). | rotina agendada |
| 2026-11-24 | Informativo | osv.dev bloqueado pela rede da rotina; DXF ainda não aberto no software de CAM da loja; distorção da lente não corrigida (já citado no README do projeto). | — |

## Execuções

- [2026-11-24](2026-11-24.md) — primeira execução: CI em todo PR, SVG em UTF-8, "Meus moldes" à prova de
  registro corrompido, fotos 16 bits/cinza, limite de dimensões da foto, NaN nos campos numéricos.
  Segunda execução no mesmo dia: espessura digitada errada não encolhe mais o molde em silêncio; PNG/WebP
  animado e formatos que celular não produz recusados.
- [2026-11-26](2026-11-26.md) — editor não estica mais as retas ajustadas de volta aos degraus da foto
  (a peça saía 1-3 mm maior); histórico à prova de data inválida; orçamento não derruba o editor.
- [2026-11-30](2026-11-30.md) — login: sessão salva só abre o app com ativação de assinatura válida; trava
  de senha errada não volta a 30 s; fila da mesa: caminho da foto validado e DXF conferido (completo e com a
  medida da fila) antes de ir para o eCutter.
- [2026-12-03](2026-12-03.md) — SAG: cantos de polígono pequeno não viram mais arco (~3 mm para fora);
  bordas retas: borda fora de esquadro de verdade (mais de 12 mm de desnível) não é mais endireitada; fila
  da mesa avisa código de forma repetido.
- [2026-12-07](2026-12-07.md) — furos: desconto de espessura não encolhe mais o diâmetro (Ø 40 saía Ø 34 em
  MDF de 18 mm); furo com duas linhas vira um só; furos guardados em "Meus moldes" e no histórico; molde
  redondo com um lado reto não vira mais círculo inteiro (vidro saía até 15 mm maior).
- [2026-12-10](2026-12-10.md) — margem de corte certa em peça de poucos cantos (retângulo com +3 mm saía ~1 mm
  por lado; L e trapézio entortavam); margem não arrasta mais os furos (até 2,6 mm); encurtar um lado não
  cruza o contorno; conferência de furos (fora da peça, na borda, colados, regras do temperado) antes do DXF,
  SAG e mesa.
- [2026-12-14](2026-12-14.md) — "Spline (suave)" não aumenta mais a peça (molde da foto 700 × 250 saía
  875 × 312; L 1000 × 600 saía 1192 × 715); furo da foto medido da borda ajustada (~1 mm fora); campo
  "Da borda ..." não troca de lado ao digitar; testes do editor no navegador e no CI.
- [2026-12-17](2026-12-17.md) — fila da mesa: SAG com raio absurdo não congela mais a tela; `NaN`/infinito
  no SAG não passa mais na conferência; arco cujo raio não bate com o centro é barrado antes da mesa.
- [2026-12-24](2026-12-24.md) — borda do molde na metade do contraste: toda peça saía ~0,4 mm maior por
  lado (círculo de 600 mm media 600,9; retângulo com retas 1000,6 × 600,8); DXF/SAG recusam furo
  inválido; teste de quadro de cabeça para baixo e girado 90° na foto.
- [2026-12-21](2026-12-21.md) — desconto de espessura não arredonda mais cada lado ao milímetro inteiro (até
  ~1 mm de erro na peça); SAG/DXF acima de 5 MB na fila da mesa é recusado antes de ler.
- [2026-12-28](2026-12-28.md) — molde encostando na área de um QR perdia um pedaço do contorno sem aviso
  (canto a 75 mm do QR: dente de 43 × 43 mm, mesma caixa externa); etiqueta com décimo de milímetro na medida
  e na espessura do vidro, e `|` no nome não desloca mais o QR.
- [2026-12-31](2026-12-31.md) — rasgo/entalhe em molde colado girado não é mais preenchido (rasgo de 60 mm a
  45° saía com +9 400 mm², mesma largura × altura); SVG e relatório mostram os furos; relatório não perde
  mais o orçamento com instruções longas; preço "1.200" não vira R$ 1,20; prévia mostra as áreas dos QR.
