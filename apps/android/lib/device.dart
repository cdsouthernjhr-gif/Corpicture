import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_core/shared_core.dart';

/// What only Android itself can do. Tests use their own version.
class Device {
  static const _channel = MethodChannel('restoreai/device');

  static const _events = EventChannel('restoreai/jobs');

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

  /// The work that Android knows, also from before the app was closed.
  Future<List<Json>> jobs() async => [for (final j in await _call<List>('jobs')) (j as Map).cast()];

  /// Changes of the running work: `id`, `status`, `progress`, `eta`, `note`, `error`, `output_path`, `stats`.
  Stream<Json> get changes => _events.receiveBroadcastStream().map((j) => (j as Map).cast());

  /// Puts work in the queue. A paused job with the same name goes on where it stopped.
  Future<void> startJob(String name, Json spec) => _call('startJob', {'id': name, 'spec': jsonEncode(spec)});

  /// With [keep] the job can be continued later.
  Future<void> stopJob(String name, {bool keep = false}) => _call('stopJob', {'id': name, 'keep': keep});

  /// Deletes the working files of a job that has ended.
  Future<void> forgetJob(String name) => _call('forgetJob', {'id': name});
}
