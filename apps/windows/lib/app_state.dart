import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';

import 'backend.dart';

export 'package:shared_core/shared_core.dart' show Json;

List<Json> _list(dynamic v) => (v as List).cast<Json>();

/// Every page of the app. Pages of the same section share one entry in the menu.
enum Place {
  dashboard('Dashboard', Area.dashboard),
  restore('Restore', Area.photo),
  colorize('Color', Area.photo),
  faces('Faces', Area.photo),
  film('Film', Area.photo),
  upscale('Upscale', Area.photo),
  edit('Edit', Area.photo),
  video('Restore', Area.video),
  scenes('Scenes', Area.video),
  frames('Frames', Area.video),
  audio('Audio', Area.audio),
  projects('Projects', Area.projects),
  models('AI Models', Area.models),
  bridge('Device Bridge', Area.bridge),
  cloud('Cloud', Area.cloud),
  queue('Jobs', Area.queue),
  hardware('Hardware', Area.hardware),
  settings('Settings', Area.settings);

  const Place(this.label, this.section);
  final String label;
  final Area section;
}

enum Area { dashboard, photo, video, audio, projects, models, bridge, cloud, queue, hardware, settings }

/// What the user did in the photo editor, with undo and redo.
class EditHistory {
  static const plain = <String, dynamic>{
    'crop': null,
    'rotate': 0,
    'exposure': 0.0,
    'brightness': 0.0,
    'contrast': 0.0,
    'auto_white_balance': false,
    'temperature': 0.0,
    'tint': 0.0,
    'saturation': 0.0,
    'sharpness': 0.0,
    'denoise': 0.0,
  };
  final _steps = <Json>[plain];
  int _at = 0;

  Json get now => _steps[_at];
  bool get canUndo => _at > 0;
  bool get canRedo => _at < _steps.length - 1;
  bool get changed => jsonEncode(now) != jsonEncode(plain);

  void add(Json step) {
    if (jsonEncode(step) == jsonEncode(now)) return;
    _steps
      ..removeRange(_at + 1, _steps.length)
      ..add(step);
    _at++;
  }

  void undo() => _at--;
  void redo() => _at++;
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

const _export = <String, dynamic>{
  'codec': 'h264',
  'quality': 'high',
  'bitrate_kbps': null,
  'fps': null,
  'audio': 'keep',
  'folder': '',
};

const defaultSound = <String, dynamic>{
  'noise': 'speech',
  'strength': 0.6,
  'hiss': 0.0,
  'hum': 0,
  'clicks': false,
  'clarity': 0.0,
  'normalize': true,
  'volume': 0.0,
  'format': 'wav',
  'quality': 'high',
};

/// The open recording and what the user chose for it.
class SoundData {
  SoundData(this.id);
  final int id;
  Json? facts; // path, format, waveform, loudness and hum
  String? playable, error;
  Json options = defaultSound;
  String folder = '';
  double position = 0;
  late final List<double> peaks = numbers(facts!['peaks']);
}

List<double> numbers(dynamic list) => (list as List).map((x) => (x as num).toDouble()).toList();

/// The waveforms of a finished job.
typedef Waves = ({String path, List<double> before, List<double> after, double seconds, double start});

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
  Json options = {
    'settings': _sceneSettings,
    'height': null,
    'fps_factor': 1,
    'only_selected': false,
    'export': _export,
    'sound': defaultSound,
  };
  Json? estimate; // disk space and memory for the current options
  String? estimateFor;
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
  Place page = Place.dashboard;
  final _last = <Area, Place>{}; // the tab that was open in each section
  String? notice; // something the user must know after the start

  List<Json> jobs = [], projects = [], models = [];
  Json hardware = {}, stats = {}, settings = {};
  int? projectId;
  Json? project;
  int? mediaId; // the open photo
  int? videoId;
  int? soundId;
  final _sounds = <int, SoundData>{};
  final _waves = <int, Waves?>{};
  final lostSounds = <int>{}; // jobs with a result that cannot be read any more
  Sound Function() newSound = FileSound.new; // tests play nothing
  final _videos = <int, VideoData>{};
  final _thumbs = <(int, int, int), Future<String?>>{};
  Map<int, Completer<String?>> _wanted = {};
  final _marks = <int, DamageMarks>{};
  final _edits = <int, EditHistory>{};
  final _films = <int, Json>{};
  bool recolor = false; // the colorization page shows the manual tool
  Timer? _timer;
  bool _disposed = false;

  Json? get media => _list(project?['media'] ?? []).where((m) => m['id'] == mediaId).firstOrNull;
  VideoData? get video => switch (_videos[videoId]) {
    final v? when v.info.isNotEmpty => v,
    _ => null,
  };
  SoundData? get sound => _sounds[soundId];
  DamageMarks marksFor(int id) => _marks.putIfAbsent(id, DamageMarks.new);

  /// The settings for a scanned film. Kept while the app is open.
  Json filmFor(int id) => _films.putIfAbsent(
    id,
    () => {
      'layer': 'auto',
      'even': 0.75,
      'ai': 0.8,
      'skin': 0.8,
      'strength': 1.1,
      'warmth': 0.0,
      'contrast': 0.4,
      'dust': 0.5,
      'lines': 0.5,
      'grain': 0.3,
      'points': <Json>[],
    },
  );
  EditHistory editsFor(int id) => _edits.putIfAbsent(id, EditHistory.new);
  Json? modelById(String id) => models.where((m) => m['id'] == id).firstOrNull;
  Json? get activeJob => jobs.where((j) => j['status'] == 'running').firstOrNull;
  bool get busy => jobs.any((j) => j['status'] == 'running' || j['status'] == 'queued');

  Future<void> connect(Api api) async {
    this.api = api;
    // Listen first, so no change between loading and listening is lost.
    api.events().listen(_onEvent, onError: (Object e) => fail('$e'), onDone: () => fail('The backend stopped.'));
    notice = ((await api.send('GET', '/health')) as Json?)?['notice'] as String?;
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
    cloud = await a.send('GET', '/cloud') as Json;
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
      case 'bridge':
        unawaited(_bridgeChanged());
      case 'cloud':
        unawaited(loadCloud().catchError((Object e) => debugPrint('cloud: $e')));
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

  // Device Bridge

  Json? bridge;
  DateTime _pairingEnds = DateTime.now();
  bool _bridgeWaits = false;
  int get pairingLeft => _pairingEnds.difference(DateTime.now()).inSeconds;

  void _setBridge(Object? answer) {
    String work(Json? b) => jsonEncode([
      for (final j in b?['jobs'] as List? ?? const []) [(j as Json)['id'], j['status']],
    ]);
    final old = bridge;
    bridge = answer as Json;
    final left = (bridge!['pairing'] as Json?)?['seconds_left'] as num?;
    if (left != null) _pairingEnds = DateTime.now().add(Duration(seconds: left.toInt()));
    // Work from phones adds projects and jobs, and takes them away again.
    if (old != null && work(old) != work(bridge)) unawaited(_reloadLists());
    _changed();
  }

  Future<void> _reloadLists() async {
    try {
      jobs = _list(await api!.send('GET', '/jobs'));
      await _loadProjects();
    } catch (e) {
      debugPrint('lists: $e');
    }
  }

  Future<void> loadBridge() async => _setBridge(await api!.send('GET', '/bridge'));

  /// During a transfer there are many of these messages. One question a second is enough.
  Future<void> _bridgeChanged() async {
    if (_bridgeWaits) return;
    _bridgeWaits = true;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    _bridgeWaits = false;
    if (_disposed) return;
    try {
      await loadBridge();
    } catch (e) {
      debugPrint('bridge: $e');
    }
  }

  Future<void> changeBridge(Json values) async => _setBridge(await api!.send('PUT', '/bridge', values));
  Future<void> openPairing() async => _setBridge(await api!.send('POST', '/bridge/pairing'));
  Future<void> closePairing() async => _setBridge(await api!.send('DELETE', '/bridge/pairing'));
  Future<void> removePhone(String id) async => _setBridge(await api!.send('DELETE', '/bridge/devices/$id'));
  Future<void> cancelPhoneJob(int id) async => _setBridge(await api!.send('POST', '/bridge/jobs/$id/cancel'));

  // Cloud

  Json? cloud;
  Json? get cloudConnection => cloud?['connection'] as Json?;

  void _setCloud(Object? answer) {
    cloud = answer as Json;
    _changed();
  }

  Future<void> loadCloud() async => _setCloud(await api!.send('GET', '/cloud'));

  /// Asks the server for its limits and use. Its answer or the problem is in [cloud].
  Future<void> checkCloud() async => _setCloud(await api!.send('POST', '/cloud/check'));
  Future<void> connectCloud(String provider, Json form) async =>
      _setCloud(await api!.send('POST', '/cloud/connection', {'provider': provider, 'form': form}));
  Future<void> setCloudWhere(String where) async => _setCloud(await api!.send('PUT', '/cloud/where', {'where': where}));
  Future<String> deleteCloudData() async {
    _setCloud(await api!.send('DELETE', '/cloud/data'));
    return 'Everything of this PC was deleted there.';
  }

  Future<String> disconnectCloud() async {
    final answer = await api!.send('DELETE', '/cloud/connection') as Json;
    _setCloud(answer);
    return answer['told'] == true
        ? 'Disconnected. Everything of this PC was deleted there.'
        : 'Disconnected here. The server could not be reached; it deletes the files by itself after its waiting time.';
  }

  Json? jobMedia(int id) => _list(project?['media'] ?? []).where((m) => m['id'] == id).firstOrNull;

  Future<Json> planCloud(int media, String type, Json params) async =>
      await api!.send('POST', '/cloud/plan', {'media_id': media, 'type': type, 'params': params}) as Json;

  /// Only call this after the user agreed to send this file.
  Future<void> sendToCloud(int media, String type, Json params, String folder) async {
    await api!.send('POST', '/cloud/jobs', {
      'media_id': media,
      'type': type,
      'params': params,
      'folder': folder,
      'consent': true,
    });
    await _loadProjects();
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

  void go(Place place) {
    page = place;
    _last[place.section] = place;
    _changed();
  }

  void openSection(Area section) => go(_last[section] ?? Place.values.firstWhere((p) => p.section == section));

  void closeNotice() {
    notice = null;
    _changed();
  }

  Future<Json> editPreview(int id, Json params) async =>
      await api!.send('POST', '/media/$id/edit/preview', params) as Json;

  /// [marks]: what is removed as dust is shown in red.
  Future<Json> filmPreview(int id, Json params, {bool marks = false}) async =>
      await api!.send('POST', '/media/$id/film/preview${marks ? '?marks=true' : ''}', params) as Json;

  Future<Uint8List> colorPreview(int id, Json look) async =>
      base64Decode((await api!.send('POST', '/media/$id/color/preview', look) as Json)['jpeg'] as String);

  /// The colorings the AI made of a photo, as small pictures.
  Future<List<(int, Uint8List)>> colorVersions(int id) async => [
    for (final v in _list(await api!.send('GET', '/media/$id/color/versions')))
      (v['version'] as int, base64Decode(v['jpeg'] as String)),
  ];

  Future<Uint8List> tintPreview(int id, Json params) async =>
      base64Decode((await api!.send('POST', '/media/$id/tint/preview', params) as Json)['jpeg'] as String);

  /// How light the painted place is, and the color the AI or the photo itself has there.
  Future<Json> suggestColor(int id, Stroke stroke) async =>
      await api!.send('POST', '/media/$id/tint/suggest', {'stroke': stroke.toJson()}) as Json;

  Future<Json> storage() async => await api!.send('GET', '/storage') as Json;

  Future<void> importProject(String path, {bool asCopy = false}) async {
    final p = await api!.send('POST', '/projects/import', {'path': path, 'as_copy': asCopy}) as Json;
    await openProject(p['id'] as int);
    jobs = _list(await api!.send('GET', '/jobs'));
    _changed();
  }

  Future<void> removeMedia(int id) async {
    await api!.send('DELETE', '/media/$id');
    if (mediaId == id) mediaId = null;
    if (videoId == id) videoId = null;
    if (soundId == id) soundId = null;
    await _loadProjects();
  }

  Future<void> pauseInstall(String id) => api!.send('POST', '/models/$id/pause');

  Future<String> verifyModel(String id) async {
    models = _list(await api!.send('POST', '/models/$id/verify'));
    _changed();
    return 'The file is intact.';
  }

  /// Space and memory for the current options. Asked once per change.
  Future<void> estimateVideo() async {
    final v = video!, key = videoOptionsKey(v);
    if (v.estimateFor == key) return;
    v.estimateFor = key;
    try {
      final e = await api!.send('POST', '/media/${v.id}/estimate', v.options) as Json?;
      if (v.estimateFor == key) v.estimate = e;
    } catch (e) {
      v.estimate = null; // for example: every scene is left out
      debugPrint('estimate: $e');
    }
    _changed();
  }

  Future<void> _loadProjects() async {
    projects = _list(await api!.send('GET', '/projects'));
    if (projectId != null) {
      final exists = projects.any((p) => p['id'] == projectId);
      project = exists ? await api!.send('GET', '/projects/$projectId') as Json : null;
      if (!exists) projectId = mediaId = videoId = soundId = null;
    }
    _changed();
  }

  Future<void> openProject(int id) async {
    projectId = id;
    mediaId = videoId = soundId = null;
    await _loadProjects();
    final media = _list(project?['media'] ?? []);
    mediaId = media.where((m) => m['kind'] == 'photo').lastOrNull?['id'] as int?;
    final v = media.where((m) => m['kind'] == 'video').lastOrNull?['id'] as int?;
    final a = media.where((m) => m['kind'] == 'audio' && m['missing'] != true).lastOrNull?['id'] as int?;
    if (v != null) await selectVideo(v);
    if (a != null) unawaited(selectSound(a));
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
    switch (m['kind']) {
      case 'video':
        await selectVideo(id);
      case 'audio':
        await selectSound(id);
        go(Place.audio);
      default:
        selectMedia(id);
    }
  }

  // --- sound ---

  Future<void> addSound(String path) async {
    if (projectId == null) await createProject('My recordings');
    final m = await api!.send('POST', '/projects/$projectId/media', {'path': path, 'sound_only': true}) as Json;
    await _loadProjects();
    await selectSound(m['id'] as int);
  }

  /// Opens a recording. Problems are shown on the page, because this can take a while.
  Future<void> selectSound(int id) async {
    soundId = id;
    final d = _sounds.putIfAbsent(id, () => SoundData(id));
    if (d.facts != null && d.playable != null) return _changed();
    d.error = null;
    _changed();
    try {
      if (d.facts == null) {
        final facts = await api!.send('GET', '/media/$id/sound') as Json;
        d.facts = facts;
        if (facts['hum'] != null) d.options = {...d.options, 'hum': facts['hum']};
        _changed();
      }
      d.playable = (await api!.send('POST', '/media/$id/listen') as Json)['path'] as String;
    } catch (e) {
      d.error = '$e';
    }
    _changed();
  }

  void setSound(Json options) {
    sound!.options = options;
    _changed();
  }

  Future<void> previewSound() =>
      api!.send('POST', '/media/$soundId/sound/preview', {'sound': sound!.options, 'start': sound!.position});

  Future<void> restoreSound() async {
    await api!.send('POST', '/media/$soundId/sound/restore', {'sound': sound!.options, 'folder': sound!.folder});
    await _loadProjects();
  }

  /// The waveforms of a finished job; null until they are loaded.
  Waves? waves(Json job) {
    final id = job['id'] as int;
    if (!_waves.containsKey(id)) {
      _waves[id] = null;
      unawaited(_loadWaves(job));
    }
    return _waves[id];
  }

  Future<void> _loadWaves(Json job) async {
    final id = job['id'] as int;
    try {
      final after = await api!.send('GET', '/jobs/$id/waveform') as Json;
      final copy = await api!.send('POST', '/jobs/$id/listen') as Json;
      final before = job['type'] == 'audio_preview'
          ? await api!.send('GET', '/jobs/$id/waveform?before=true') as Json
          : null;
      _waves[id] = (
        path: copy['path'] as String,
        before: before == null ? const [] : numbers(before['peaks']),
        after: numbers(after['peaks']),
        seconds: ((after['info'] as Json)['seconds'] as num).toDouble(),
        start: ((job['stats'] as Json?)?['start'] as num? ?? 0).toDouble(),
      );
    } catch (e) {
      debugPrint('waveform: $e');
      lostSounds.add(id); // for example: the user deleted the result
    }
    _changed();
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
    go(Place.restore);
  }

  /// Puts a repaired picture back into its video.
  Future<void> useInVideo(String path) async {
    final m = media!, n = m['frame_index'] as int;
    await selectVideo(m['frame_of'] as int);
    await fixFrames({'start': n, 'end': n + 1, 'path': path});
    showFrame(n);
    go(Place.frames);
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

  Future<void> startJob(String type, Json params) async {
    await api!.send('POST', '/jobs', {'media_id': mediaId, 'type': type, 'params': params});
    await _loadProjects(); // the job counts
  }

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
