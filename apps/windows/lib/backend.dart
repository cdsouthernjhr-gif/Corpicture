import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_core/shared_core.dart';

typedef ApiException = AppException;

/// Calls the local backend. Tests replace it with a fake.
abstract class Api {
  Future<dynamic> send(String method, String path, [Object? body]);
  Stream<Map<String, dynamic>> events();
  void close();
}

class HttpApi implements Api {
  HttpApi(this.port, this.token);
  final int port;
  final String token;
  final _client = HttpClient();
  WebSocket? _socket;

  @override
  Future<dynamic> send(String method, String path, [Object? body]) async {
    final req = await _client.openUrl(method, Uri.parse('http://127.0.0.1:$port$path'));
    req.headers.set('x-restoreai-token', token);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
    }
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    final data = text.isEmpty ? null : jsonDecode(text);
    if (res.statusCode < 400) return data;
    final detail = data is Map ? data['detail'] : null;
    if (detail is List && detail.isNotEmpty) throw ApiException('${detail.first['loc'].last}: ${detail.first['msg']}');
    throw ApiException(
      '${detail ?? 'The backend answered with error ${res.statusCode}.'}',
      code: data is Map ? data['code'] as String? : null,
      fix: data is Map && data['code'] != 'INVALID_INPUT' && data['code'] != 'BUSY' ? data['fix'] as String? : null,
    );
  }

  @override
  Stream<Map<String, dynamic>> events() async* {
    final socket = await WebSocket.connect('ws://127.0.0.1:$port/events', headers: {'x-restoreai-token': token});
    _socket = socket;
    await for (final message in socket) {
      yield jsonDecode(message as String) as Map<String, dynamic>;
    }
  }

  @override
  void close() {
    _socket?.close();
    _client.close(force: true);
  }
}

/// Finds and starts the Python backend. It watches this app's process id and
/// stops by itself when the app ends.
class BackendProcess {
  BackendProcess._(this.process, this.api, this.errors);
  final Process process;
  final HttpApi api;
  final List<String> errors;

  static Directory? findRoot() {
    for (final start in [File(Platform.resolvedExecutable).parent, Directory.current]) {
      var dir = start.absolute;
      while (true) {
        if (File('${dir.path}/windows_engine/api/server.py').existsSync()) return dir;
        if (dir.parent.path == dir.path) break;
        dir = dir.parent;
      }
    }
    return null;
  }

  static String findPython(Directory root) {
    final candidates = [
      ?Platform.environment['RESTOREAI_PYTHON'],
      if (Platform.isWindows) ...['${root.path}\\python\\python.exe', '${root.path}\\.venv\\Scripts\\python.exe'],
      if (!Platform.isWindows) '${root.path}/.venv/bin/python',
    ];
    return candidates.firstWhere(
      (p) => File(p).existsSync(),
      orElse: () => throw ApiException('Python is not set up. Run scripts\\windows\\setup_environment.ps1 first.'),
    );
  }

  static Future<BackendProcess> start() async {
    final root = findRoot();
    if (root == null) throw ApiException('The engine folder is missing. Extract the whole ZIP and try again.');
    final process = await Process.start(
      findPython(root),
      ['-m', 'windows_engine.api.server'],
      workingDirectory: root.path,
      environment: {'PYTHONIOENCODING': 'utf-8', 'PYTHONDONTWRITEBYTECODE': '1', 'RESTOREAI_PARENT_PID': '$pid'},
    );
    final errors = <String>[], stuck = <String>[];
    process.stderr.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen((line) {
      errors.add(line);
      // A slow start writes where it is, once a minute, with the newest call first.
      if (line.startsWith('Timeout (')) stuck.clear();
      if (line.trimLeft().startsWith('File ') && !line.contains('<frozen') && stuck.length < 8) stuck.add(line.trim());
      if (errors.length > 20) errors.removeAt(0);
      debugPrint(line);
    });
    final ready = Completer<Map<String, dynamic>>();
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (!ready.isCompleted) ready.complete(jsonDecode(line) as Map<String, dynamic>);
          },
          onDone: () {
            if (!ready.isCompleted) ready.completeError(ApiException('The backend stopped.\n${errors.join('\n')}'));
          },
        );
    // The first start from a hard disk, with a virus scanner that reads every file, can take minutes.
    final info = await ready.future.timeout(
      const Duration(minutes: 10),
      onTimeout: () {
        process.kill();
        throw ApiException('The engine did not start within 10 minutes. It was busy here:\n${stuck.join('\n')}');
      },
    );
    if (info['error'] != null) throw ApiException(info['error'] as String);
    return BackendProcess._(process, HttpApi(info['port'] as int, info['token'] as String), errors);
  }
}
