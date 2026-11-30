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

  Future<void> _download(QueuedMold m) => _run(m.id, () async {
    final dxf = await QueueClient.dxf(m.id);
    final problem = m.dxfProblem(dxf);
    if (problem != null) {
      if (!mounted) return;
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
      if (go != true) return;
    }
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
                busy: _busyId == m.id,
                onDownload: () => _download(m),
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
  final bool busy;
  final VoidCallback onDownload;
  final VoidCallback? onPhoto;
  final ValueChanged<MoldStatus> onStatus;

  const _MoldCard({
    required this.mold,
    required this.busy,
    required this.onDownload,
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
          const SizedBox(height: 12),
          if (busy)
            const LinearProgressIndicator()
          else
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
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
