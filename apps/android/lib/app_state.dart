import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';

import 'device.dart';
import 'store.dart';

const writtenBy = 'RestoreAI Studio for Android 0.4.0';

const mediaTypes = {
  'photo': ['image/jpeg', 'image/png', 'image/webp', 'image/bmp', 'image/heic', 'image/heif'],
  'video': ['video/*'],
  'audio': ['audio/*'],
};

const defaultSound = <String, dynamic>{
  'noise': 'speech',
  'strength': 0.6,
  'hiss': 0.0,
  'hum': 0, // -1 removes what is found
  'clarity': 0.0,
  'normalize': true,
  'volume': 0.0,
  'format': 'wav',
  'quality': 'high',
};

const _modelFor = {
  'photo_upscale': 'realesr-general-x4v3',
  'photo_repair': 'lama-opencv',
  'photo_colorize': 'ddcolor-tiny-fp16',
  'audio_restore': 'deepfilternet3',
};

/// The port of the Device Bridge, unless another program on the PC uses it.
const bridgePort = 47653;

/// Results larger than this are refused, because other apps cannot open them.
const maxResultPixels = 200000000;

class AppState extends ChangeNotifier {
  AppState(this.device, this.open, this.loadModels);
  final Device device;

  /// Opens the database in a folder. Tests give their own.
  final Future<Store> Function(String folder) open;
  final Future<List<Json>> Function() loadModels;

  /// Plays sound. Tests set their own.
  Sound Function() newSound = FileSound.new;

  late Store store;
  late String files, cache;
  List<Json> projects = [];
  Json? project, capabilities;
  Map<String, List<Json>> media = {'photo': [], 'video': [], 'audio': []};
  List<Json> jobs = [], models = [], pcs = [];

  /// What each paired PC said last, or its `error`.
  final pcAbout = <String, Json>{};
  String? pc; // the PC for new work; null: this phone
  StreamSubscription<Json>? _changes;
  final _ending = <int>{};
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
      models = [
        for (final m in await loadModels()) {...m},
      ];
      await _reconnect();
      pcs = await device.pcs();
      ready = true;
      _log('started');
      notifyListeners();
      await measure();
      for (final pc in pcs) {
        unawaited(askPc(pc['id'] as String));
      }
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
    final running = {for (final j in jobs) j['id']: j};
    jobs = [
      for (final j in await store.jobs())
        {
          ...j,
          if (running[j['id']] case final r?) ...{'progress': r['progress'], 'eta': r['eta']},
        },
    ];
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

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  // Windows PCs

  Future<void> askPc(String id) async {
    pcAbout.remove(id);
    notifyListeners();
    Json about;
    try {
      about = await device.aboutPc(id);
    } on AppException catch (e) {
      about = {'error': e.message};
    }
    if (!pcs.any((pc) => pc['id'] == id)) return;
    pcAbout[id] = about;
    notifyListeners();
  }

  Future<void> pair({String? code}) async {
    final before = {for (final pc in pcs) pc['id']};
    await device.pairFinish(code);
    pcs = await device.pcs();
    _log('paired');
    notifyListeners();
    for (final pc in pcs) {
      if (!before.contains(pc['id']) || pcAbout[pc['id']]?['error'] != null) unawaited(askPc(pc['id'] as String));
    }
  }

  Future<String?> removePc(Json pc) async {
    for (final j in jobs.where((j) => j['device_id'] == pc['id'] && !_over(j['status'])).toList()) {
      await cancelJob(j);
    }
    final told = await device.removePc(pc['id'] as String);
    pcs = await device.pcs();
    pcAbout.remove(pc['id']);
    if (this.pc == pc['id']) this.pc = null;
    notifyListeners();
    return told ? null : 'Removed here. The PC could not be reached, so remove this phone there too.';
  }

  /// Chooses where new work is done. The choice stays until the app is closed.
  void usePc(String? id) {
    pc = id;
    notifyListeners();
    if (id != null) unawaited(askPc(id));
  }

  /// Made on this phone or for it, so its file is here.
  static bool isOurs(Json job) => job['location'] == ProcessingLocation.localAndroid.id || job['device_id'] != null;

  // Restoring

  static String _name(Json job) => 'job-${job['id']}-${'${job['created_at']}'.replaceAll(RegExp(r'\D'), '')}';

  /// Brings the list together with the work that Android did while the app was closed.
  Future<void> _reconnect() async {
    await _changes?.cancel();
    _changes = device.changes.listen((r) => unawaited(_changed(r)));
    final known = {for (final r in await device.jobs()) r['id'] as String: r};
    for (final job in [...jobs]) {
      if (!isOurs(job) || _over(job['status'])) continue;
      final report = known.remove(_name(job));
      if (report != null) {
        await _changed(report);
      } else if (job['status'] != 'interrupted') {
        await _set(job, {'status': 'interrupted', 'note': 'The app was closed. It starts again from the beginning.'});
      }
    }
    for (final r in known.values) {
      if (models.any((m) => r['id'] == 'model-${m['id']}')) {
        await _changed(r);
      } else {
        // Work of a job that is not in the list any more.
        await device.stopJob(r['id'] as String);
        await device.forgetJob(r['id'] as String);
      }
    }
    _findModels();
  }

  static bool _over(Object? status) => const ['done', 'failed', 'cancelled'].contains(status);

  Future<void> _set(Json job, Json values) async {
    job.addAll(values);
    await store.updateJob(job['id'] as int, values);
    notifyListeners();
  }

  /// Takes over one report from Android.
  Future<void> _changed(Json r) async {
    final name = r['id'] as String, status = r['status'] as String;
    final model = models.where((m) => name == 'model-${m['id']}').firstOrNull;
    if (model != null) {
      model
        ..['job'] = _over(status) ? null : r
        ..['error'] = r['error'];
      if (_over(status) && status != 'failed') await device.forgetJob(name);
      _findModels();
      return notifyListeners();
    }
    final job = jobs.where((j) => _name(j) == name).firstOrNull;
    // The job was deleted while it was still running.
    if (job == null) return _over(status) ? device.forgetJob(name) : null;
    if (_ending.contains(job['id'])) return;
    if (job['status'] == status && !_over(status)) {
      job.addAll({'progress': r['progress'], 'eta': r['eta'], 'note': r['note']});
      return notifyListeners();
    }
    job['eta'] = r['eta'];
    if (!_over(status)) {
      return _set(job, {
        'status': status,
        'progress': r['progress'],
        'note': r['note'],
        if (status == 'running') 'started_at': now(),
      });
    }
    _ending.add(job['id'] as int);
    try {
      await _set(job, {
        'status': status,
        'progress': r['progress'],
        'note': r['note'],
        'error': r['error'],
        'error_code': r['error_code'],
        'output_path': r['output_path'],
        'stats': r['stats'] == null ? null : (r['stats'] as Map).cast<String, dynamic>(),
        'finished_at': now(),
      });
      _log('${job['type']} $status ${r['error_code'] ?? ''}');
      await device.forgetJob(name);
    } finally {
      _ending.remove(job['id']);
    }
  }

  void _findModels() {
    for (final m in models) {
      final asset = (m['android'] as Json)['asset'] != null;
      m['ready'] = asset || File(_modelPath(m)).existsSync();
    }
  }

  String _modelPath(Json m) => p.join(files, 'Models', '${m['id']}.onnx');
  Json modelFor(String type) => models.firstWhere((m) => m['id'] == _modelFor[type]);

  /// Why a model may not work here, or null.
  String? warning(Json model) {
    final need = (model['android'] as Json)['ram_mb'] as int, has = capabilities?['ram_bytes'] as num?;
    // Android and the other apps need about 1.5 GB themselves.
    if (has == null || has / 1e6 >= need + 1500) return null;
    return 'This device has ${fileSize(has)} of memory. This function may not work here; the Windows app has it too.';
  }

  /// Starts work on one photo or recording.
  Future<int> restore(Json media, String type, Json params) async {
    if (type == 'audio_preview') {
      // Only the last preview of a recording is kept.
      for (final old in jobs.where((j) => j['type'] == type && j['media_id'] == media['id']).toList()) {
        await deleteJob(old);
      }
    }
    final id = await store.addJob(media, type, params, pc: type == 'audio_preview' ? null : pc);
    await _begin(id);
    return id;
  }

  Future<void> _begin(int id) async {
    await _load();
    final job = jobs.firstWhere((j) => j['id'] == id);
    try {
      await _send(job);
    } on AppException catch (e) {
      await _set(job, {'status': 'failed', 'error': e.message, 'error_code': e.code});
      rethrow;
    }
  }

  /// The PC has the same functions under the same names. Only sound settings are arranged differently there.
  static Json _forPc(Json job) {
    final params = job['params'] as Json;
    return job['type'] == 'audio_restore' ? params['sound'] as Json : params;
  }

  Future<void> _send(Json job) {
    final type = job['type'] as String, params = job['params'] as Json;
    if (job['device_id'] != null) {
      final kind = type.split('_').first;
      return device.startJob(_name(job), {
        'type': 'pc_job',
        'pc': job['device_id'],
        'kind': kind,
        'work': type,
        'source': job['source_path'],
        'results': p.join(files, 'Results'),
        'params': _forPc(job),
      });
    }
    final sound = params['sound'] as Json?;
    final model = sound != null && sound['noise'] != 'speech' ? null : modelFor(sound == null ? type : 'audio_restore');
    final android = model?['android'] as Json?;
    if (model != null && model['ready'] != true) {
      throw AppException('Download the AI model for this first.', code: 'MODEL_NOT_INSTALLED');
    }
    return device.startJob(_name(job), {
      'type': type,
      'source': job['source_path'],
      'results': p.join(files, 'Results'),
      'params': params,
      if (model != null)
        'model': {
          'ram_mb': android!['ram_mb'],
          'lean': android['lean'],
          if (android['asset'] != null)
            'asset': 'packages/restoreai_models/${android['asset']}'
          else
            'path': _modelPath(model),
        },
    });
  }

  /// Continues a paused job, or does a failed one again.
  Future<void> resumeJob(Json job) async {
    await _send(job);
    await _set(job, {'status': 'queued', 'error': null, 'error_code': null, 'note': null, 'finished_at': null});
  }

  Future<void> pauseJob(Json job) => device.stopJob(_name(job), keep: true);

  Future<void> cancelJob(Json job) async {
    await device.stopJob(_name(job));
    // Android does not know a job whose working files are gone.
    if (job['status'] == 'interrupted') await _set(job, {'status': 'cancelled', 'finished_at': now()});
  }

  /// Takes a job out of the list and deletes its result.
  Future<void> deleteJob(Json job) async {
    if (!_over(job['status'])) await device.stopJob(_name(job));
    await store.deleteJob(job['id'] as int);
    await device.forgetJob(_name(job));
    await _delete(Store.jobFiles(job).toList());
    await _load();
  }

  static bool canPause(Json job) => job['type'] == 'photo_upscale' || job['device_id'] != null;

  /// Puts a result in the project like an imported file, so that it can be restored further.
  Future<Json> continueWith(Json job) async {
    final from = File(job['output_path'] as String);
    final media = (this.media.values.expand((l) => l)).firstWhere((m) => m['id'] == job['media_id']);
    final kind = p.extension(from.path) == '.mp4' ? 'video' : media['kind'] as String;
    final folder = await Directory(p.join(files, 'Originals', 'result-${job['id']}-${newUid().substring(0, 8)}'))
        .create(recursive: true);
    final copy = await from.copy(p.join(folder.path, p.basename(from.path)));
    final info = await device.mediaInfo(copy.path, kind);
    final id = await store.addMedia(job['project_id'] as int, copy.path, kind, copy.lengthSync(), info);
    await _load();
    return this.media[kind]!.firstWhere((m) => m['id'] == id);
  }

  Future<String> exportResult(Json job) => exportFile(job['output_path'] as String);

  // AI models

  Future<void> downloadModel(Json m) async {
    m['error'] = null;
    notifyListeners();
    await device.startJob('model-${m['id']}', {
      'type': 'model_download',
      'params': {'id': m['id'], 'url': m['download_url'], 'size': m['file_size_bytes'], 'sha256': m['sha256']},
    });
  }

  Future<void> pauseModel(Json m) => device.stopJob('model-${m['id']}', keep: true);
  Future<void> cancelModel(Json m) => device.stopJob('model-${m['id']}');

  Future<void> deleteModel(Json m) async {
    if (jobs.any((j) => _modelFor[j['type']] == m['id'] && const ['queued', 'running'].contains(j['status']))) {
      throw AppException('This model is being used. Wait until the work has ended.', code: 'BUSY');
    }
    final f = File(_modelPath(m));
    if (f.existsSync()) await f.delete();
    _findModels();
    notifyListeners();
  }

  Future<void> renameProject(int id, String name) async {
    await store.renameProject(id, name);
    await _load();
  }

  Future<void> duplicateProject(int id) async {
    await store.duplicateProject(id);
    await _load();
  }

  Future<void> _stop(String key, int id) async {
    for (final j in jobs.where((j) => j[key] == id)) {
      if (!_over(j['status'])) await device.stopJob(_name(j));
    }
  }

  Future<void> deleteProject(int id) async {
    await _stop('project_id', id);
    await _delete(await store.deleteProject(id));
    await _load();
  }

  Future<void> removeMedia(int id) async {
    await _stop('media_id', id);
    await _delete(await store.removeMedia(id));
    await _load();
  }

  /// Deletes only files this app made, never a file somewhere else.
  Future<void> _delete(List<String> paths) async {
    for (final path in paths) {
      if (p.isWithin(p.join(files, 'Results'), path) && File(path).existsSync()) await File(path).delete();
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

  Future<String> exportMedia(Json m) => exportFile(m['path'] as String);

  Future<String> exportFile(String path) async {
    final name = fileName(path), ext = p.extension(name).toLowerCase().replaceFirst('.', '');
    final type = switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' || 'webp' || 'bmp' || 'heic' || 'heif' => 'image/$ext',
      'wav' => 'audio/x-wav',
      'm4a' => 'audio/mp4',
      'mp4' => 'video/mp4',
      _ => 'application/octet-stream',
    };
    final saved = await device.export(path, name, type);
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

    return {
      'Imported files': size(p.join(files, 'Originals')),
      'Results': size(p.join(files, 'Results')),
      'AI models': size(p.join(files, 'Models')),
      'Unfinished work': size(p.join(files, 'Jobs')),
      'Temporary files': size(cache),
    };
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
    for (final m in models.where((m) => m['error'] != null && m['job'] == null)) {
      m['error'] = null;
      await device.forgetJob('model-${m['id']}'); // the part that was downloaded
    }
    final results = Directory(p.join(files, 'Results')), kept = jobs.expand(Store.jobFiles).toSet();
    // A result that was just finished may not be in the list yet.
    if (results.existsSync() && !jobs.any((j) => j['status'] == 'running')) {
      for (final f in results.listSync()) {
        if (!kept.contains(f.path)) remove(f);
      }
    }
    return freed == 0 ? 'There was nothing to clean.' : 'Freed ${fileSize(freed)}';
  }
}
