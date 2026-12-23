import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';

import 'backend.dart';

typedef Json = Map<String, dynamic>;

List<Json> _list(dynamic v) => (v as List).cast<Json>();

/// Positions in the menu, for buttons that open a tool.
const restorePage = 1, colorizePage = 2, facePage = 3, upscalePage = 4, videoPage = 5, framesPage = 7;

/// One brush stroke in photo pixels. The backend draws the same strokes.
class Stroke {
  Stroke(this.width, this.erase, Offset start, {this.color}) : points = [start];
  final double width;
  final bool erase;
  final String? color; // #rrggbb, only when recoloring
  final List<Offset> points;

  Json toJson() => {
    'points': [
      for (final p in points) ...[p.dx.roundToDouble(), p.dy.roundToDouble()],
    ],
    'width': width,
    'erase': erase,
    'color': ?color,
  };
}

/// What the user marked as damaged on one photo. Kept while the app is open.
class DamageMarks {
  final strokes = <Stroke>[];
  bool auto = false;
  double sensitivity = 0.5;
  Uint8List? suggestion;
  final colorStrokes = <Stroke>[];

  bool get isEmpty => !auto && strokes.every((s) => s.erase);
  Json toJson() => {
    'auto': auto,
    'sensitivity': sensitivity,
    'strokes': [for (final s in strokes) s.toJson()],
  };
}

const _sceneSettings = <String, dynamic>{
  'denoise': 1,
  'deblock': false,
  'fade': 0.5,
  'deflicker': false,
  'stabilize': false,
  'sharpen': 0.3,
  'brightness': 0,
  'contrast': 0,
  'saturation': 0,
  'warmth': 0,
  'enhance': false,
  'colorize': 0,
};

/// The open video with its scenes, and what the user chose for it.
class VideoData {
  VideoData(this.id);
  final int id;
  String path = '';
  Json info = {};
  List<Json> scenes = [];
  List<int> fixed = [];
  int frame = 0;
  int revision = 0; // goes up when a frame was repaired, so pictures are loaded again
  Json options = {'settings': _sceneSettings, 'height': null, 'fps_factor': 1, 'only_selected': false};
  int? previewFrame;
  String? previewOptions;

  int get frames => info['frames'] as int;
  double get fps {
    final p = (info['fps'] as String).split('/').map(double.parse).toList();
    return p.length == 2 ? p[0] / p[1] : p[0];
  }

  String get rate => '${fps.toStringAsFixed(fps == fps.roundToDouble() ? 0 : 2)} fps';

  String time(int frame) {
    final t = frame / fps, m = t ~/ 60;
    final rest = (t - m * 60).toStringAsFixed(2).padLeft(5, '0');
    return m < 60 ? '$m:$rest' : '${m ~/ 60}:${'${m % 60}'.padLeft(2, '0')}:$rest';
  }
}

/// Everything the pages show. The backend is the source of truth.
class AppState extends ChangeNotifier {
  Api? api;
  String? fatal;
  bool ready = false;
  int page = 0;

  List<Json> jobs = [], projects = [], models = [];
  Json hardware = {}, stats = {}, settings = {};
  int? projectId;
  Json? project;
  int? mediaId; // the open photo
  int? videoId;
  final _videos = <int, VideoData>{};
  final _thumbs = <(int, int, int), Future<String?>>{};
  Map<int, Completer<String?>> _wanted = {};
  final _marks = <int, DamageMarks>{};
  bool recolor = false; // the colorization page shows the manual tool
  Timer? _timer;
  bool _disposed = false;

  Json? get media => _list(project?['media'] ?? []).where((m) => m['id'] == mediaId).firstOrNull;
  VideoData? get video => switch (_videos[videoId]) {
    final v? when v.info.isNotEmpty => v,
    _ => null,
  };
  DamageMarks marksFor(int id) => _marks.putIfAbsent(id, DamageMarks.new);
  Json? modelById(String id) => models.where((m) => m['id'] == id).firstOrNull;
  Json? get activeJob => jobs.where((j) => j['status'] == 'running').firstOrNull;
  bool get busy => jobs.any((j) => j['status'] == 'running' || j['status'] == 'queued');

  Future<void> connect(Api api) async {
    this.api = api;
    // Listen first, so no change between loading and listening is lost.
    api.events().listen(_onEvent, onError: (Object e) => fail('$e'), onDone: () => fail('The backend stopped.'));
    await refresh();
    ready = true;
    _changed();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _loadStats());
  }

  void fail(String message) {
    if (_disposed) return;
    fatal ??= message;
    _timer?.cancel();
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    api?.close();
    super.dispose();
  }

  Future<void> refresh() async {
    final a = api!;
    jobs = _list(await a.send('GET', '/jobs'));
    projects = _list(await a.send('GET', '/projects'));
    models = _list(await a.send('GET', '/models'));
    hardware = await a.send('GET', '/hardware') as Json;
    settings = await a.send('GET', '/settings') as Json;
    stats = await a.send('GET', '/stats') as Json;
    _changed();
  }

  Future<void> _loadStats() async {
    try {
      stats = await api!.send('GET', '/stats') as Json;
      _changed();
    } catch (e) {
      debugPrint('stats: $e'); // the event stream reports a lost backend
    }
  }

  void _onEvent(Json e) {
    switch (e['type']) {
      case 'job':
        final job = e['job'] as Json;
        final i = jobs.indexWhere((j) => j['id'] == job['id']);
        i < 0 ? jobs.insert(0, job) : jobs[i] = job;
        if (job['type'] == 'video_scenes' && job['status'] == 'done' && job['media_id'] == videoId) {
          unawaited(loadVideo().catchError((Object e) => debugPrint('video: $e')));
        }
      case 'progress':
        final i = jobs.indexWhere((j) => j['id'] == e['id']);
        if (i >= 0) jobs[i] = {...jobs[i], 'progress': e['progress'], 'eta': e['eta']};
      case 'hardware':
        unawaited(_loadHardware());
      case 'models':
        unawaited(_loadModels());
    }
    _changed();
  }

  Future<void> _loadHardware() async {
    hardware = await api!.send('GET', '/hardware') as Json;
    _changed();
  }

  Future<void> _loadModels() async {
    models = _list(await api!.send('GET', '/models'));
    _changed();
  }

  Future<void> installModel(String id) async {
    models = _list(await api!.send('POST', '/models/$id/install'));
    _changed();
  }

  Future<void> cancelInstall(String id) => api!.send('POST', '/models/$id/cancel');

  Future<void> removeModel(String id) async {
    models = _list(await api!.send('DELETE', '/models/$id'));
    _changed();
  }

  /// Turns automatic scratch detection on (with this sensitivity) or off (null).
  Future<void> suggestDamage(int id, double? sensitivity) async {
    final marks = marksFor(id);
    marks.auto = false;
    marks.suggestion = null;
    if (sensitivity != null) {
      final r = await api!.send('POST', '/media/$id/damage', {'sensitivity': sensitivity}) as Json;
      marks
        ..sensitivity = sensitivity
        ..suggestion = base64Decode(r['png'] as String)
        ..auto = true;
    }
    _changed();
  }

  Future<List<Json>> findFaces(int id) async => _list(await api!.send('GET', '/media/$id/faces'));

  void marksChanged() => _changed();

  void go(int index) {
    page = index;
    _changed();
  }

  Future<void> _loadProjects() async {
    projects = _list(await api!.send('GET', '/projects'));
    if (projectId != null) {
      final exists = projects.any((p) => p['id'] == projectId);
      project = exists ? await api!.send('GET', '/projects/$projectId') as Json : null;
      if (!exists) projectId = mediaId = videoId = null;
    }
    _changed();
  }

  Future<void> openProject(int id) async {
    projectId = id;
    mediaId = videoId = null;
    await _loadProjects();
    final media = _list(project?['media'] ?? []);
    mediaId = media.where((m) => m['kind'] != 'video').lastOrNull?['id'] as int?;
    final v = media.where((m) => m['kind'] == 'video').lastOrNull?['id'] as int?;
    if (v != null) await selectVideo(v);
    _changed();
  }

  void selectMedia(int id) {
    mediaId = id;
    _changed();
  }

  Future<void> createProject(String name) async {
    final p = await api!.send('POST', '/projects', {'name': name}) as Json;
    await openProject(p['id'] as int);
  }

  Future<void> renameProject(Json p, String name) async {
    await api!.send('PUT', '/projects/${p['id']}', {'name': name, 'notes': p['notes']});
    await _loadProjects();
  }

  Future<void> duplicateProject(int id) async {
    await api!.send('POST', '/projects/$id/duplicate');
    await _loadProjects();
  }

  Future<void> deleteProject(int id) async {
    await api!.send('DELETE', '/projects/$id');
    jobs.removeWhere((j) => j['project_id'] == id);
    await _loadProjects();
  }

  Future<void> exportProject(int id, String path) => api!.send('POST', '/projects/$id/export', {'path': path});

  Future<void> addMedia(String path) async {
    if (projectId == null) await createProject('My photos');
    final m = await api!.send('POST', '/projects/$projectId/media', {'path': path}) as Json;
    await _loadProjects();
    final id = m['id'] as int;
    m['kind'] == 'video' ? await selectVideo(id) : selectMedia(id);
  }

  // --- video ---

  Future<void> selectVideo(int id) async {
    videoId = id;
    _videos.putIfAbsent(id, () => VideoData(id));
    _changed();
    await loadVideo();
  }

  Future<void> loadVideo() async {
    final v = _videos[videoId]!;
    final d = await api!.send('GET', '/media/${v.id}/video') as Json;
    v
      ..path = d['path'] as String
      ..info = d['info'] as Json
      ..scenes = _list(d['scenes'])
      ..fixed = (d['fixed'] as List).cast<int>();
    if (v.frame >= v.frames) v.frame = 0;
    _changed();
  }

  Future<void> findScenes() => api!.send('POST', '/media/$videoId/scenes/find');

  void showFrame(int n) {
    video!.frame = n;
    _changed();
  }

  void setVideoOption(String key, Object? value) {
    video!.options = {...video!.options, key: value};
    _changed();
  }

  Future<Json> frame(int id, int n) async => await api!.send('GET', '/media/$id/frames/$n') as Json;

  /// A small picture of a frame. Requests of the same moment are sent together.
  Future<String?> thumb(VideoData v, int n) => _thumbs.putIfAbsent((v.id, v.revision, n), () {
    if (_wanted.isEmpty) {
      scheduleMicrotask(() async {
        final wanted = _wanted;
        _wanted = {};
        final all = wanted.keys.toList();
        for (var i = 0; i < all.length; i += 60) {
          final part = all.skip(i).take(60);
          var paths = <int, String>{};
          try {
            final r = _list(await api!.send('GET', '/media/${v.id}/thumbs?frames=${part.join(',')}'));
            paths = {for (final t in r) t['frame'] as int: t['path'] as String};
          } catch (e) {
            debugPrint('thumbs: $e'); // shown as an empty picture
          }
          for (final f in part) {
            wanted[f]!.complete(paths[f]);
          }
        }
      });
    }
    return (_wanted[n] = Completer<String?>()).future;
  });

  Future<void> _scenes(String method, String path, Object? body) async {
    final v = video!;
    v.scenes = _list(await api!.send(method, '/media/${v.id}/scenes$path', body));
    _changed();
  }

  Future<void> changeScenes(Json body) => _scenes('PUT', '', body);
  Future<void> splitScene(int frame) => _scenes('POST', '/split', {'frame': frame});
  Future<void> mergeScene(int id) => _scenes('POST', '/$id/merge', null);

  void _setFixed(VideoData v, dynamic answer) {
    v.fixed = ((answer as Json)['fixed'] as List).cast<int>();
    v.revision++;
    _changed();
  }

  Future<void> fixFrames(Json body) async {
    final v = video!;
    _setFixed(v, await api!.send('PUT', '/media/${v.id}/frames', body));
  }

  Future<void> resetFrames(int start, int end) async {
    final v = video!;
    _setFixed(v, await api!.send('POST', '/media/${v.id}/frames/reset', {'start': start, 'end': end}));
  }

  /// Opens one frame in the photo tools.
  Future<void> editFrame(int n) async {
    final m = await api!.send('POST', '/media/$videoId/frames/$n/edit') as Json;
    await _loadProjects();
    selectMedia(m['id'] as int);
    go(restorePage);
  }

  /// Puts a repaired picture back into its video.
  Future<void> useInVideo(String path) async {
    final m = media!, n = m['frame_index'] as int;
    await selectVideo(m['frame_of'] as int);
    await fixFrames({'start': n, 'end': n + 1, 'path': path});
    showFrame(n);
    go(framesPage);
  }

  /// Everything a time estimate depends on.
  String videoOptionsKey(VideoData v) => jsonEncode([
    v.options,
    for (final s in v.scenes) [s['excluded'], s['settings']],
  ]);

  Future<void> previewVideo() async {
    final v = video!;
    v
      ..previewFrame = v.frame
      ..previewOptions = videoOptionsKey(v);
    await api!.send('POST', '/media/${v.id}/preview', {...v.options, 'frame': v.frame});
  }

  Future<void> restoreVideo() => api!.send('POST', '/media/$videoId/restore', video!.options);
  Future<void> pauseJob(int id) => api!.send('POST', '/jobs/$id/pause');

  Future<void> startJob(String type, Json params) =>
      api!.send('POST', '/jobs', {'media_id': mediaId, 'type': type, 'params': params});
  Future<void> cancelJob(int id) => api!.send('POST', '/jobs/$id/cancel');
  Future<void> resumeJob(int id) => api!.send('POST', '/jobs/$id/resume');

  Future<void> scanHardware() async {
    hardware = await api!.send('POST', '/hardware/scan') as Json;
    _changed();
  }

  Future<void> saveSettings(Json value) async {
    settings = await api!.send('PUT', '/settings', value) as Json;
    _changed();
  }

  Future<String> cleanTemp() async {
    final r = await api!.send('POST', '/temp/clean') as Json;
    await _loadStats();
    return '${r['freed_gb']} GB freed';
  }
}
