import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_core/shared_core.dart';

import 'device.dart';
import 'store.dart';

const writtenBy = 'RestoreAI Studio for Android 0.2.0';

const mediaTypes = {
  'photo': ['image/jpeg', 'image/png', 'image/webp', 'image/bmp', 'image/heic', 'image/heif'],
  'video': ['video/*'],
  'audio': ['audio/*'],
};

class AppState extends ChangeNotifier {
  AppState(this.device, this.open);
  final Device device;

  /// Opens the database in a folder. Tests give their own.
  final Future<Store> Function(String folder) open;

  late Store store;
  late String files, cache;
  List<Json> projects = [];
  Json? project, capabilities;
  Map<String, List<Json>> media = {'photo': [], 'video': [], 'audio': []};
  bool ready = false, importing = false;
  String? error, notice;

  Future<void> start() async {
    error = null;
    notifyListeners();
    try {
      final f = await device.folders();
      files = f['files'] as String;
      cache = f['cache'] as String;
      store = await open(f['database'] as String);
      notice = store.notice;
      await _load();
      ready = true;
      _log('started');
      notifyListeners();
      await measure();
    } catch (e) {
      error = '$e';
      notifyListeners();
    }
  }

  /// Never writes names of files or projects.
  void _log(String text) {
    try {
      final f = File(p.join(files, 'logs', 'restoreai.log'));
      f.parent.createSync(recursive: true);
      if (f.existsSync() && f.lengthSync() > 500000) f.renameSync('${f.path}.old');
      f.writeAsStringSync('${now()} $text\n', mode: FileMode.append);
    } on FileSystemException catch (e) {
      debugPrint('log: $e');
    }
  }

  Future<void> _load() async {
    projects = await store.projects();
    media = {for (final k in mediaTypes.keys) k: await store.media(k)};
    final id = project?['id'] as int?;
    project = id != null && projects.any((x) => x['id'] == id) ? await store.project(id) : null;
    notifyListeners();
  }

  Future<void> measure() async {
    capabilities = await device.capabilities();
    notifyListeners();
  }

  Future<void> openProject(int id) async {
    project = await store.project(id);
    notifyListeners();
  }

  Future<int> createProject(String name) async {
    final id = await store.createProject(name);
    await _load();
    await openProject(id);
    return id;
  }

  Future<void> renameProject(int id, String name) async {
    await store.renameProject(id, name);
    await _load();
  }

  Future<void> duplicateProject(int id) async {
    await store.duplicateProject(id);
    await _load();
  }

  Future<void> deleteProject(int id) async {
    await _delete(await store.deleteProject(id));
    await _load();
  }

  Future<void> removeMedia(int id) async {
    await _delete(await store.removeMedia(id));
    await _load();
  }

  /// Deletes only copies this app made, never a file somewhere else.
  Future<void> _delete(List<String> paths) async {
    for (final path in paths) {
      if (!p.isWithin(p.join(files, 'Originals'), path)) continue;
      final folder = File(path).parent;
      if (folder.existsSync()) await folder.delete(recursive: true);
    }
  }

  /// Lets the user choose files and puts them in the project, or in a new one.
  Future<String?> import(String kind, {int? into}) =>
      _import(() => device.pick(mediaTypes[kind]!, multiple: true), kind, into);

  Future<String?> importUri(String uri, String kind, {int? into}) =>
      _import(() async => [await device.importUri(uri)], kind, into);

  Future<String?> _import(Future<List<Json>> Function() choose, String kind, int? into) async {
    if (importing) throw AppException('Another import is still running.', code: 'BUSY');
    importing = true;
    notifyListeners();
    var added = 0;
    final failed = <String>[];
    try {
      final chosen = await choose();
      if (chosen.isEmpty) return null;
      var project = into;
      for (final f in chosen) {
        final path = f['path'] as String;
        try {
          final info = await device.mediaInfo(path, kind);
          project ??= await store.createProject(p.basenameWithoutExtension(f['name'] as String));
          await store.addMedia(project, path, kind, f['size'] as int, info);
          added++;
        } on AppException catch (e) {
          await _delete([path]);
          failed.add('${f['name']}: ${e.message}');
          _log('import failed: ${e.code}');
        }
      }
      _log('imported $added $kind');
    } finally {
      importing = false;
      await _load();
    }
    if (failed.isNotEmpty) throw AppException([if (added > 0) 'Added: $added.', ...failed].join(' '));
    return 'Added: $added. The originals were not changed.';
  }

  /// A picture of a video, made once and kept in the cache.
  Future<String> thumbnail(Json m) async {
    final to = p.join(cache, 'thumbnails', '${m['id']}-${(m['path'] as String).hashCode.toUnsigned(32)}.jpg');
    return File(to).existsSync() ? to : device.thumbnail(m['path'] as String, to);
  }

  Future<String> exportProject(int id) async {
    final f = File(p.join(cache, 'project-$id.restoreai.json'));
    await f.parent.create(recursive: true); // Android may have emptied the cache
    await f.writeAsString(await store.exportProject(id, writtenBy));
    try {
      final saved = await device.export(f.path, p.basename(f.path), 'application/json');
      return 'Saved as Download/RestoreAI/${saved['name']}. Photos and videos are not part of this file.';
    } finally {
      await f.delete();
    }
  }

  Future<String> exportMedia(Json m) async {
    final name = fileName(m['path'] as String);
    final ext = p.extension(name).toLowerCase();
    final type = switch (m['kind']) {
      'photo' => 'image/${const {'.jpg': 'jpeg'}[ext] ?? ext.replaceFirst('.', '')}',
      _ => 'application/octet-stream',
    };
    final saved = await device.export(m['path'] as String, name, type);
    return 'Saved as Download/RestoreAI/${saved['name']}';
  }

  /// The text of a chosen project file, or null when the user chose nothing.
  Future<String?> pickProjectFile() async {
    final chosen = await device.pick(const ['application/json', 'application/octet-stream']);
    if (chosen.isEmpty) return null;
    final path = chosen.single['path'] as String;
    try {
      if ((chosen.single['size'] as int) > maxProjectFileBytes) {
        throw AppException('This file is too large for a project file.', code: 'PROJECT_INVALID');
      }
      return await File(path).readAsString();
    } on FileSystemException {
      // Also thrown for a file that is not text.
      throw AppException('This is not a RestoreAI project file, or it is damaged.', code: 'PROJECT_INVALID');
    } finally {
      await _delete([path]);
    }
  }

  Future<void> importProject(String text, {bool asCopy = false}) async {
    final id = await store.importProject(text, asCopy: asCopy);
    await _load();
    await openProject(id);
  }

  Future<Map<String, int>> storage() async {
    int size(String folder) {
      final d = Directory(folder);
      if (!d.existsSync()) return 0;
      return d
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .fold(0, (sum, f) => sum + f.lengthSync());
    }

    return {'Imported files': size(p.join(files, 'Originals')), 'Temporary files': size(cache)};
  }

  /// Removes files that can be made again, and imported copies no project uses.
  Future<String> cleanUp() async {
    if (importing) throw AppException('Wait until the import has ended.', code: 'BUSY');
    var freed = 0;
    void remove(FileSystemEntity e) {
      freed += e is File
          ? e.lengthSync()
          : (e as Directory).listSync(recursive: true).whereType<File>().fold(0, (s, f) => s + f.lengthSync());
      e.deleteSync(recursive: true);
    }

    final thumbs = Directory(p.join(cache, 'thumbnails')), originals = Directory(p.join(files, 'Originals'));
    if (thumbs.existsSync()) remove(thumbs);
    final used = {for (final list in media.values) ...list.map((m) => p.dirname(m['path'] as String))};
    if (originals.existsSync()) {
      for (final d in originals.listSync()) {
        if (!used.contains(d.path)) remove(d);
      }
    }
    return freed == 0 ? 'There was nothing to clean.' : 'Freed ${fileSize(freed)}';
  }
}
