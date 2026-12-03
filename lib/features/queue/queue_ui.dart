import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../mold_scan/services/web_download.dart';
import '../mold_scan/theme/mold_scan_colors.dart';
import '../mold_scan/theme/mold_scan_theme.dart';
import 'queue_client_web.dart';
import 'table_job.dart';

/// Asks for the e-mail and password of the queue (created by the
/// administrator) and signs in.
class QueueLoginForm extends StatefulWidget {
  final VoidCallback onSignedIn;

  const QueueLoginForm({super.key, required this.onSignedIn});

  @override
  State<QueueLoginForm> createState() => _QueueLoginFormState();
}

class _QueueLoginFormState extends State<QueueLoginForm> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_email.text.trim().isEmpty || _password.text.isEmpty) {
      setState(() => _error = 'Escreva o e-mail e a senha da fila da mesa.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await QueueClient.signIn(_email.text, _password.text);
    if (!mounted) return;
    if (err == null) {
      _password.clear();
      widget.onSignedIn();
    } else {
      setState(() {
        _busy = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AutofillGroup(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          autofillHints: const [AutofillHints.email],
          decoration: const InputDecoration(
            labelText: 'E-mail da fila da mesa',
            prefixIcon: Icon(Icons.alternate_email),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _password,
          obscureText: true,
          autocorrect: false,
          autofillHints: const [AutofillHints.password],
          onSubmitted: (_) => _busy ? null : _go(),
          decoration: const InputDecoration(
            labelText: 'Senha',
            prefixIcon: Icon(Icons.lock_outline),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Text(_error!, style: const TextStyle(color: MoldScanColors.danger)),
        ],
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: _busy ? null : _go,
          icon: const Icon(Icons.login, size: 20),
          label: Text(_busy ? 'Entrando…' : 'Entrar na fila'),
        ),
      ],
    ),
  );
}

/// Confirms and sends [job] to the table's queue, signing in first if needed.
/// Returns true when it was sent.
Future<bool> sendToTable(
  BuildContext context,
  TableJob job, {
  Uint8List? photo,
}) async {
  final sent = await showDialog<bool>(
    context: context,
    builder: (_) => _SendDialog(job: job, photo: photo),
  );
  if (sent == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Enviado para a mesa: pedido ${job.order.trim()}, ${job.client.trim()}.',
        ),
      ),
    );
  }
  return sent == true;
}

class _SendDialog extends StatefulWidget {
  final TableJob job;
  final Uint8List? photo;

  const _SendDialog({required this.job, this.photo});

  @override
  State<_SendDialog> createState() => _SendDialogState();
}

class _SendDialogState extends State<_SendDialog> {
  bool _signedIn = QueueClient.signedIn;
  bool _busy = false;
  String? _error;

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await QueueClient.send(widget.job, photo: widget.photo);
      if (mounted) Navigator.of(context).pop(true);
    } on QueueException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
        _signedIn = QueueClient.signedIn;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final j = widget.job;
    final (rw, rh) = j.rect;
    return AlertDialog(
      title: const Text('Enviar para a mesa'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Pedido ${j.order.trim()} · ${j.client.trim()}\n'
                '${j.reference.trim().isEmpty ? '' : '${j.reference.trim()}\n'}'
                'Retângulo para o pedido: $rw × $rh mm\n'
                'Vendedor: ${j.seller}',
                style: const TextStyle(height: 1.5),
              ),
              const SizedBox(height: 14),
              if (!_signedIn)
                QueueLoginForm(
                  onSignedIn: () {
                    setState(() => _signedIn = true);
                    _send();
                  },
                )
              else if (_busy)
                const LinearProgressIndicator(),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(color: MoldScanColors.danger),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        if (_signedIn)
          FilledButton(
            onPressed: _busy ? null : _send,
            child: Text(_busy ? 'Enviando…' : 'Enviar'),
          ),
      ],
    );
  }
}

/// The "Mesa" tab: the molds waiting for the cutting table.
class TableQueuePage extends StatefulWidget {
  const TableQueuePage({super.key});

  @override
  State<TableQueuePage> createState() => _TableQueuePageState();
}

class _TableQueuePageState extends State<TableQueuePage> {
  List<QueuedMold>? _items;
  MoldStatus? _filter = MoldStatus.waiting;
  bool _loading = false;
  String? _error;
  String? _busyId;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (QueueClient.signedIn) _load();
    // New molds show up without anyone touching the screen.
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && QueueClient.signedIn && !_loading) _load(quiet: true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final items = await QueueClient.list(status: _filter);
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
        _loading = false;
      });
    } on QueueException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  Future<void> _run(String id, Future<void> Function() action) async {
    setState(() => _busyId = id);
    try {
      await action();
    } on QueueException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// Asks, with the problem spelled out, whether to go on with a file that
  /// did not pass the check. True: download anyway.
  Future<bool> _confirmProblem(String problem) async {
    if (!mounted) return false;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confira antes de cortar'),
        content: Text(
          '$problem\n\nPeça ao vendedor para enviar o molde de novo. '
          'Só baixe assim se tiver certeza da medida.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Não baixar'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Baixar mesmo assim'),
          ),
        ],
      ),
    );
    return go == true;
  }

  Future<void> _downloadSag(QueuedMold m) => _run(m.id, () async {
    final sag = await QueueClient.sag(m.id);
    if (sag == null) {
      throw const QueueException(
        'Este molde foi enviado sem o SAG. Peça ao vendedor para enviar de novo.',
      );
    }
    final problem = m.sagProblem(sag);
    if (problem != null && !await _confirmProblem(problem)) return;
    downloadBytes(
      sag.codeUnits,
      m.sagFileName ?? 'molde.sag',
      'application/octet-stream',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 15),
        content: Text(
          'Copie ${m.sagFileName} para a pasta SHAPE do PC do eCutter e digite '
          '${m.shapeCode} no campo Forma da peça do pedido ${m.order}.',
        ),
      ),
    );
  });

  Future<void> _download(QueuedMold m) => _run(m.id, () async {
    final dxf = await QueueClient.dxf(m.id);
    final problem = m.dxfProblem(dxf);
    if (problem != null && !await _confirmProblem(problem)) return;
    downloadBytes(dxf.codeUnits, m.fileName, 'application/dxf');
  });

  Future<void> _setStatus(QueuedMold m, MoldStatus s) => _run(m.id, () async {
    await QueueClient.setStatus(m.id, s);
    await _load(quiet: true);
  });

  Future<void> _photo(QueuedMold m) => _run(m.id, () async {
    final bytes = await QueueClient.photo(m.photoPath!);
    if (!mounted) return;
    if (bytes == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não consegui abrir a foto.')),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) =>
          Dialog(child: InteractiveViewer(child: Image.memory(bytes))),
    );
  });

  @override
  Widget build(BuildContext context) {
    if (!QueueClient.signedIn) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Fila da mesa', style: MoldScanType.headline(30)),
            const SizedBox(height: 8),
            const Text(
              'Os moldes enviados pelos vendedores aparecem aqui, com o pedido, o '
              'cliente e o arquivo DXF. Entre com o e-mail e a senha da fila.',
              style: TextStyle(
                color: MoldScanColors.textSecondary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 18),
            QueueLoginForm(
              onSignedIn: () {
                setState(() {});
                _load();
              },
            ),
          ],
        ),
      );
    }
    final items = _items;
    final repeated = items == null
        ? const <String>{}
        : QueuedMold.repeatedCodes(items);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Fila da mesa', style: MoldScanType.headline(30)),
            ),
            IconButton(
              tooltip: 'Atualizar',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
            TextButton(
              onPressed: () => setState(() {
                QueueClient.signOut();
                _items = null;
              }),
              child: const Text('Sair'),
            ),
          ],
        ),
        Text(
          QueueClient.email ?? '',
          style: const TextStyle(color: MoldScanColors.textSecondary),
        ),
        const SizedBox(height: 14),
        const _HowToCard(),
        const SizedBox(height: 14),
        SegmentedButton<MoldStatus?>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: MoldStatus.waiting, label: Text('Aguardando')),
            ButtonSegment(value: MoldStatus.cut, label: Text('Cortados')),
            ButtonSegment(value: null, label: Text('Todos')),
          ],
          selected: {_filter},
          onSelectionChanged: (s) {
            setState(() => _filter = s.first);
            _load();
          },
        ),
        const SizedBox(height: 16),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              _error!,
              style: const TextStyle(color: MoldScanColors.danger),
            ),
          ),
        if (_loading && items == null)
          const LinearProgressIndicator()
        else if (items != null && items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'Nenhum molde nesta lista.',
              style: TextStyle(color: MoldScanColors.textSecondary),
            ),
          )
        else if (items != null)
          for (final m in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _MoldCard(
                mold: m,
                codeRepeated: repeated.contains(m.shapeCode),
                busy: _busyId == m.id,
                onDownload: () => _download(m),
                onDownloadSag: m.shapeCode == null
                    ? null
                    : () => _downloadSag(m),
                onPhoto: m.photoPath == null ? null : () => _photo(m),
                onStatus: (s) => _setStatus(m, s),
              ),
            ),
      ],
    );
  }
}

class _MoldCard extends StatelessWidget {
  final QueuedMold mold;

  /// Another mold in the list has the same shape code.
  final bool codeRepeated;
  final bool busy;
  final VoidCallback onDownload;
  final VoidCallback? onDownloadSag;
  final VoidCallback? onPhoto;
  final ValueChanged<MoldStatus> onStatus;

  const _MoldCard({
    required this.mold,
    this.codeRepeated = false,
    required this.busy,
    required this.onDownload,
    required this.onDownloadSag,
    required this.onPhoto,
    required this.onStatus,
  });

  static String _date(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final m = mold;
    final done = m.status == MoldStatus.cut;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: MoldScanColors.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: done ? MoldScanColors.border : MoldScanColors.accentAlt,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  'Pedido ${m.order}',
                  style: MoldScanType.headline(26),
                ),
              ),
              Text(
                m.status.label,
                style: TextStyle(
                  color: done
                      ? MoldScanColors.textSecondary
                      : MoldScanColors.accentAlt,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(m.client, style: const TextStyle(fontSize: 17)),
          if (m.reference.isNotEmpty)
            Text(
              m.reference,
              style: const TextStyle(color: MoldScanColors.textSecondary),
            ),
          const SizedBox(height: 8),
          Text(
            'Retângulo ${m.rectWidth} × ${m.rectHeight} mm  ·  '
            'peça ${m.widthMm.round()} × ${m.heightMm.round()} mm'
            '${m.thicknessMm == null ? '' : '  ·  ${m.thicknessMm!.toStringAsFixed(m.thicknessMm! % 1 == 0 ? 0 : 1)} mm'}'
            '${m.material.isEmpty ? '' : '  ·  ${m.material}'}',
            style: const TextStyle(height: 1.4),
          ),
          Text(
            'Vendedor ${m.seller}  ·  ${_date(m.createdAt)}',
            style: const TextStyle(color: MoldScanColors.textSecondary),
          ),
          if (m.shapeCode != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Text(
                  'Código da forma  ',
                  style: TextStyle(color: MoldScanColors.textSecondary),
                ),
                SelectableText(m.shapeCode!, style: MoldScanType.readout(24)),
              ],
            ),
            if (codeRepeated)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Atenção: outro molde desta lista tem o mesmo código. Na '
                  'pasta SHAPE um arquivo apaga o outro: corte um de cada vez '
                  'e baixe o SAG de novo logo antes de cortar.',
                  style: TextStyle(
                    color: MoldScanColors.danger,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 12),
          if (busy)
            const LinearProgressIndicator()
          else
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (onDownloadSag != null)
                  FilledButton.icon(
                    onPressed: onDownloadSag,
                    icon: const Icon(Icons.download, size: 20),
                    label: const Text('Baixar SAG (mesa)'),
                  ),
                if (onDownloadSag != null)
                  OutlinedButton.icon(
                    onPressed: onDownload,
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('DXF'),
                  )
                else
                  FilledButton.icon(
                    onPressed: onDownload,
                    icon: const Icon(Icons.download, size: 20),
                    label: const Text('Baixar DXF'),
                  ),
                if (onPhoto != null)
                  OutlinedButton.icon(
                    onPressed: onPhoto,
                    icon: const Icon(Icons.photo_outlined, size: 18),
                    label: const Text('Foto'),
                  ),
                if (m.status == MoldStatus.waiting)
                  OutlinedButton.icon(
                    onPressed: () => onStatus(MoldStatus.cut),
                    icon: const Icon(Icons.check, size: 18),
                    label: const Text('Marcar como cortado'),
                  )
                else
                  TextButton(
                    onPressed: () => onStatus(MoldStatus.waiting),
                    child: const Text('Voltar para aguardando'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// The steps from a mold in this list to the cut, for whoever is at the
/// eCutter and the table.
class _HowToCard extends StatelessWidget {
  const _HowToCard();

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: MoldScanColors.surface,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: MoldScanColors.border),
    ),
    child: const ExpansionTile(
      title: Text('Como levar o molde para a mesa'),
      childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 14),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '1. Toque em "Baixar SAG (mesa)" no molde.\n'
          '2. No PC do eCutter, copie o arquivo (nome de 8 caracteres) para a pasta '
          r'C:\trajetoria CNC\SHAPE'
          '.\n'
          '3. No eCutter, na peça do pedido, digite o código da forma no campo "Forma".\n'
          '4. Otimize e use "Transmitir" (não "Salvar"): é o que gera o arquivo '
          '.r01 da mesa.\n'
          '5. No Edit-Way, abra o .r01 e confira o desenho antes de cortar.\n'
          '6. Depois do corte, volte aqui e toque em "Marcar como cortado".',
          style: TextStyle(color: MoldScanColors.textSecondary, height: 1.5),
        ),
      ],
    ),
  );
}
