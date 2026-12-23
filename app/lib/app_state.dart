import 'dart:async';

import 'package:flutter/foundation.dart';

import 'backend.dart';

typedef Json = Map<String, dynamic>;

List<Json> _list(dynamic v) => (v as List).cast<Json>();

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
  int? mediaId;
  Timer? _timer;
  bool _disposed = false;

  Json? get media => _list(project?['media'] ?? []).where((m) => m['id'] == mediaId).firstOrNull;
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
      case 'progress':
        final i = jobs.indexWhere((j) => j['id'] == e['id']);
        if (i >= 0) jobs[i] = {...jobs[i], 'progress': e['progress'], 'eta': e['eta']};
      case 'hardware':
        unawaited(_loadHardware());
    }
    _changed();
  }

  Future<void> _loadHardware() async {
    hardware = await api!.send('GET', '/hardware') as Json;
    _changed();
  }

  void go(int index) {
    page = index;
    _changed();
  }

  Future<void> _loadProjects() async {
    projects = _list(await api!.send('GET', '/projects'));
    if (projectId != null) {
      final exists = projects.any((p) => p['id'] == projectId);
      project = exists ? await api!.send('GET', '/projects/$projectId') as Json : null;
      if (!exists) projectId = mediaId = null;
    }
    _changed();
  }

  Future<void> openProject(int id) async {
    projectId = id;
    mediaId = null;
    await _loadProjects();
    mediaId = _list(project?['media'] ?? []).lastOrNull?['id'] as int?;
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

  Future<void> addPhoto(String path) async {
    if (projectId == null) await createProject('My photos');
    final m = await api!.send('POST', '/projects/$projectId/media', {'path': path}) as Json;
    await _loadProjects();
    selectMedia(m['id'] as int);
  }

  Future<void> upscale(int scale) =>
      api!.send('POST', '/jobs', {'media_id': mediaId, 'type': 'photo_upscale', 'scale': scale});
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
