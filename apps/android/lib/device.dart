import 'package:flutter/services.dart';
import 'package:shared_core/shared_core.dart';

/// What only Android itself can do. Tests use their own version.
class Device {
  static const _channel = MethodChannel('restoreai/device');

  Future<T> _call<T>(String method, [Json? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments) as T;
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Android reported a problem.', code: e.code);
    }
  }

  Future<Json> _map(String method, [Json? arguments]) async => (await _call<Map>(method, arguments)).cast();

  /// `files`, `cache` and `database` folders of the app.
  Future<Json> folders() => _map('folders');
  Future<Json> capabilities() => _map('capabilities');

  /// Lets the user choose files. Returns `path`, `name` and `size` of the copies inside the app.
  Future<List<Json>> pick(List<String> types, {bool multiple = false}) async => [
    for (final m in await _call<List>('pick', {'types': types, 'multiple': multiple})) (m as Map).cast(),
  ];
  Future<Json> importUri(String uri) => _map('importUri', {'uri': uri});
  Future<Json> mediaInfo(String path, String kind) => _map('mediaInfo', {'path': path, 'kind': kind});
  Future<String> thumbnail(String path, String to) => _call('thumbnail', {'path': path, 'to': to});

  /// Saves a copy in Download/RestoreAI and returns its `name` and `uri`.
  Future<Json> export(String path, String name, String mime) =>
      _map('export', {'path': path, 'name': name, 'mime': mime});
}
