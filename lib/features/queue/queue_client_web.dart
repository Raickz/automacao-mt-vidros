import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'table_job.dart';

class QueueException implements Exception {
  final String message;
  const QueueException(this.message);
  @override
  String toString() => message;
}

/// The shop's queue of molds waiting for the cutting table, kept in a
/// Supabase project (REST over fetch; no extra package). Employees sign in
/// with an e-mail and password created by the administrator; the publishable
/// key below is public by design — the database only answers to a signed-in
/// user (row level security, admin/banco_schema.sql).
class QueueClient {
  static const _url = 'https://pmbquybxkdzveuueuqoa.supabase.co';
  static const _key = 'sb_publishable_a6_XeMVF6_PpLl--khlDIA_DW5I0Atd';
  static const _sessionKey = 'mt_queue_session_v1';

  static web.Storage get _s => web.window.localStorage;

  // ---- session -----------------------------------------------------------

  static Map<String, dynamic>? _session() {
    try {
      final raw = _s.getItem(_sessionKey);
      if (raw == null) return null;
      final m = jsonDecode(raw);
      return m is Map<String, dynamic> && m['at'] is String ? m : null;
    } catch (_) {
      return null;
    }
  }

  static bool get signedIn => _session() != null;
  static String? get email => _session()?['email'] as String?;

  static void signOut() {
    try {
      _s.removeItem(_sessionKey);
    } catch (_) {}
  }

  static bool _store(Object? body) {
    if (body is! Map ||
        body['access_token'] is! String ||
        body['refresh_token'] is! String) {
      return false;
    }
    final user = body['user'];
    final expiresIn = body['expires_in'] is num
        ? (body['expires_in'] as num).toInt()
        : 3600;
    try {
      _s.setItem(
        _sessionKey,
        jsonEncode({
          'at': body['access_token'],
          'rt': body['refresh_token'],
          'exp': DateTime.now()
              .add(Duration(seconds: expiresIn))
              .millisecondsSinceEpoch,
          'email': user is Map ? user['email'] : null,
          'uid': user is Map ? user['id'] : null,
        }),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Null when it worked, else what to tell the user.
  static Future<String?> signIn(String email, String password) async {
    try {
      final r = await _fetch(
        'POST',
        '/auth/v1/token?grant_type=password',
        json: {'email': email.trim(), 'password': password},
      );
      if (r.status == 200 && _store(r.json)) return null;
      if (r.status == 400 || r.status == 401) {
        return 'E-mail ou senha incorretos.';
      }
      return r.error('Não foi possível entrar');
    } on QueueException catch (e) {
      return e.message;
    }
  }

  /// A valid access token, renewed if it is about to expire.
  static Future<String> _token() async {
    final s = _session();
    if (s == null) throw const QueueException('Entre com seu e-mail e senha.');
    final exp = s['exp'] is int ? s['exp'] as int : 0;
    if (DateTime.now().millisecondsSinceEpoch < exp - 60000) {
      return s['at'] as String;
    }
    final r = await _fetch(
      'POST',
      '/auth/v1/token?grant_type=refresh_token',
      json: {'refresh_token': s['rt']},
    );
    if (r.status == 200 && _store(r.json)) return _session()!['at'] as String;
    signOut();
    throw const QueueException('Sua sessão venceu. Entre de novo.');
  }

  // ---- queue -------------------------------------------------------------

  /// Sends [job] (and the photo, if any) to the queue.
  static Future<void> send(TableJob job, {Uint8List? photo}) async {
    final token = await _token();
    final uid = _session()?['uid'];
    var photoPath = photo == null || uid is! String
        ? null
        : QueuedMold.safePhotoPath(
            '$uid/${DateTime.now().millisecondsSinceEpoch}.png',
          );
    if (photo != null && photoPath != null) {
      final up = await _fetch(
        'POST',
        '/storage/v1/object/fotos/$photoPath',
        token: token,
        bytes: photo,
        contentType: 'image/png',
      );
      // The mold still goes without the picture if only that fails.
      if (up.status != 200) photoPath = null;
    }
    final row = job.toRow(photoPath: photoPath);
    var r = await _fetch(
      'POST',
      '/rest/v1/moldes',
      token: token,
      json: row,
      extra: {'Prefer': 'return=minimal'},
    );
    // A database made before the SAG columns existed (admin/banco_schema.sql
    // not run again yet) refuses them: send the mold the old way, without
    // the SAG, so the queue keeps working.
    if (r.status == 400 && r.mentionsNewColumns) {
      row
        ..remove('sag')
        ..remove('codigo_forma');
      r = await _fetch(
        'POST',
        '/rest/v1/moldes',
        token: token,
        json: row,
        extra: {'Prefer': 'return=minimal'},
      );
    }
    if (r.status != 201) {
      throw QueueException(r.error('Não foi possível enviar'));
    }
  }

  static const _listColumns =
      'id,criado_em,vendedor,pedido,cliente,referencia,material,espessura_mm,'
      'largura_mm,altura_mm,ret_largura_mm,ret_altura_mm,foto_path,'
      'codigo_forma,status';

  static Future<List<QueuedMold>> list({MoldStatus? status}) async {
    final token = await _token();
    final filter = status == null ? '' : '&status=eq.${status.value}';
    var r = await _fetch(
      'GET',
      '/rest/v1/moldes?select=$_listColumns&order=criado_em.desc&limit=100$filter',
      token: token,
    );
    if (r.status == 400 && r.mentionsNewColumns) {
      // Database without the SAG columns yet: list it the old way.
      r = await _fetch(
        'GET',
        '/rest/v1/moldes?select=${_listColumns.replaceFirst('codigo_forma,', '')}'
            '&order=criado_em.desc&limit=100$filter',
        token: token,
      );
    }
    final body = r.json;
    if (r.status != 200 || body is! List) {
      throw QueueException(r.error('Não foi possível carregar a fila'));
    }
    return [
      for (final j in body)
        if (QueuedMold.fromJson(j) case final QueuedMold m) m,
    ];
  }

  static Future<String> dxf(String id) async {
    final token = await _token();
    final r = await _fetch(
      'GET',
      '/rest/v1/moldes?id=eq.${Uri.encodeQueryComponent(id)}&select=dxf',
      token: token,
      maxBytes: _maxFileReply,
    );
    final body = r.json;
    if (r.status != 200 ||
        body is! List ||
        body.isEmpty ||
        body.first is! Map ||
        (body.first as Map)['dxf'] is! String) {
      throw QueueException(r.error('Não foi possível baixar o DXF'));
    }
    return (body.first as Map)['dxf'] as String;
  }

  /// The .sag text of a queued mold (null for molds sent before it existed).
  static Future<String?> sag(String id) async {
    final token = await _token();
    final r = await _fetch(
      'GET',
      '/rest/v1/moldes?id=eq.${Uri.encodeQueryComponent(id)}&select=sag',
      token: token,
      maxBytes: _maxFileReply,
    );
    final body = r.json;
    if (r.status != 200 || body is! List) {
      throw QueueException(r.error('Não foi possível baixar o SAG'));
    }
    if (body.isEmpty || body.first is! Map) return null;
    final s = (body.first as Map)['sag'];
    return s is String && s.isNotEmpty ? s : null;
  }

  static Future<void> setStatus(String id, MoldStatus status) async {
    final token = await _token();
    final cut = status == MoldStatus.cut;
    final r = await _fetch(
      'PATCH',
      '/rest/v1/moldes?id=eq.${Uri.encodeQueryComponent(id)}',
      token: token,
      json: {
        'status': status.value,
        'cortado_em': cut ? DateTime.now().toUtc().toIso8601String() : null,
        'cortado_por': cut ? (_session()?['uid'] as String?) : null,
      },
      extra: {'Prefer': 'return=minimal'},
    );
    if (r.status != 204 && r.status != 200) {
      throw QueueException(r.error('Não foi possível atualizar'));
    }
  }

  static Future<Uint8List?> photo(String path) async {
    final token = await _token();
    final r = await _fetch(
      'GET',
      '/storage/v1/object/authenticated/fotos/$path',
      token: token,
    );
    return r.status == 200 ? r.bytes : null;
  }

  // ---- transport ---------------------------------------------------------

  /// A SAG/DXF reply bigger than this is refused without reading it all
  /// (JSON escaping can grow the text; [QueuedMold.maxFileChars] is the
  /// real limit on the file itself).
  static const _maxFileReply = 3 * QueuedMold.maxFileChars;

  static Future<_Reply> _fetch(
    String method,
    String path, {
    String? token,
    Object? json,
    Uint8List? bytes,
    String? contentType,
    Map<String, String> extra = const {},
    int? maxBytes,
  }) async {
    final h = web.Headers()
      ..append('apikey', _key)
      ..append('Authorization', 'Bearer ${token ?? _key}');
    extra.forEach((k, v) => h.append(k, v));
    JSAny? body;
    if (json != null) {
      h.append('Content-Type', 'application/json');
      body = jsonEncode(json).toJS;
    } else if (bytes != null) {
      h.append('Content-Type', contentType ?? 'application/octet-stream');
      body = bytes.toJS;
    }
    try {
      final res = await web.window
          .fetch(
            '$_url$path'.toJS,
            web.RequestInit(method: method, headers: h, body: body),
          )
          .toDart;
      if (maxBytes != null) {
        final declared = int.tryParse(res.headers.get('content-length') ?? '');
        if (declared != null && declared > maxBytes) {
          throw const _TooLarge();
        }
      }
      final buf = await res.arrayBuffer().toDart;
      if (maxBytes != null && buf.toDart.lengthInBytes > maxBytes) {
        throw const _TooLarge();
      }
      return _Reply(res.status, buf.toDart.asUint8List());
    } on _TooLarge {
      throw const QueueException(
        'O arquivo deste molde é grande demais (mais de 5 MB) para ser um molde do app.',
      );
    } catch (_) {
      throw const QueueException(
        'Sem conexão com a internet. Confira o sinal e tente de novo.',
      );
    }
  }
}

class _TooLarge implements Exception {
  const _TooLarge();
}

class _Reply {
  final int status;
  final Uint8List bytes;
  const _Reply(this.status, this.bytes);

  Object? get json {
    try {
      return jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
  }

  /// The reply says the database has no `sag` / `codigo_forma` column.
  bool get mentionsNewColumns {
    final t = utf8.decode(bytes, allowMalformed: true);
    return t.contains('codigo_forma') ||
        t.contains("'sag'") ||
        t.contains('.sag');
  }

  String error(String fallback) {
    final j = json;
    final m = j is Map
        ? (j['message'] ?? j['msg'] ?? j['error_description'])
        : null;
    if (status == 401 || status == 403) {
      return '$fallback: sem permissão. Entre de novo.';
    }
    return m is String && m.isNotEmpty
        ? '$fallback: $m'
        : '$fallback ($status).';
  }
}
