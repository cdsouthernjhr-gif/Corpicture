import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:shared_core/shared_core.dart';
import 'package:sqflite/sqflite.dart';

String now() => '${DateTime.now().toUtc().toIso8601String().split('.').first}+00:00';

String newUid([Random? random]) {
  final r = random ?? Random.secure();
  return [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
}

/// Projects and media in SQLite, with the same tables as on Windows.
class Store {
  Store._(this.db, this.notice);
  final Database db;

  /// What the user must know about the opening, for example that a backup was used.
  final String? notice;

  static const _file = 'restoreai.db', _keep = 5;

  static Future<Store> open(String folder, List<List<String>> migrations, {DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final path = p.join(folder, _file), backups = Directory(p.join(folder, 'backups'));
    await backups.create(recursive: true);
    Future<Database> start() async {
      final db = await f.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: migrations.length,
          singleInstance: false,
          onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, to) => _migrate(db, migrations, 0),
          onUpgrade: (db, from, to) => _migrate(db, migrations, from),
          onDowngrade: (_, _, _) => throw AppException(
            'Your projects were saved by a newer version of RestoreAI Studio.',
            code: 'DATABASE_NEWER',
            fix: 'Install the newer version again. Nothing was changed.',
          ),
        ),
      );
      final check = await db.rawQuery('PRAGMA quick_check(1)');
      if (check.first.values.first != 'ok') {
        await db.close();
        throw const FormatException('damaged');
      }
      return db;
    }

    List<File> saved() =>
        backups.listSync().whereType<File>().where((f) => f.path.endsWith('.db')).toList()
          ..sort((a, b) => b.path.compareTo(a.path));

    Database db;
    String? notice;
    try {
      db = await start();
    } on AppException {
      rethrow;
    } catch (e) {
      // Only a damaged file is replaced. The damaged one is kept.
      final damaged = e is FormatException || '$e'.contains('not a database') || '$e'.contains('malformed');
      if (!damaged) rethrow;
      final aside = '$path.damaged-${DateTime.now().millisecondsSinceEpoch}';
      await File(path).rename(aside);
      final last = saved().firstOrNull;
      if (last != null) await last.copy(path);
      db = await start();
      notice = last == null
          ? 'The project list was damaged and a new one was started. The damaged file was kept.'
          : 'The project list was damaged. The backup of ${p.basenameWithoutExtension(last.path)} is used now.';
    }
    // One copy a day, while nothing is being written.
    final today = File(p.join(backups.path, '${now().split('T').first}.db'));
    if (!today.existsSync()) {
      final part = await File(path).copy('${today.path}.part');
      await part.rename(today.path);
      for (final old in saved().skip(_keep)) {
        await old.delete();
      }
    }
    return Store._(db, notice);
  }

  static Future<void> _migrate(Database db, List<List<String>> migrations, int from) async {
    for (final statements in migrations.skip(from)) {
      for (final s in statements) {
        await db.execute(s);
      }
    }
  }

  Future<List<Json>> projects() async => [
    for (final r in await db.rawQuery(
      'SELECT p.*, (SELECT COUNT(*) FROM media_files m WHERE m.project_id = p.id) AS media_count '
      'FROM projects p ORDER BY updated_at DESC, id DESC',
    ))
      {...r},
  ];

  Future<Json> project(int id) async {
    final rows = await db.query('projects', where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) throw AppException('This project no longer exists.', code: 'NOT_FOUND');
    final media = await db.query('media_files', where: 'project_id = ?', whereArgs: [id], orderBy: 'id');
    return {...rows.single, 'media': media.map(_media).toList()};
  }

  /// All media of one kind, newest first.
  Future<List<Json>> media(String kind) async =>
      (await db.query('media_files', where: 'kind = ?', whereArgs: [kind], orderBy: 'id DESC')).map(_media).toList();

  static Json _media(Map<String, Object?> r) => {
    ...r,
    'info': r['info'] == null ? null : jsonDecode(r['info'] as String),
    'missing': !File(r['path'] as String).existsSync(),
  };

  static String _name(String name) {
    final n = name.trim();
    if (n.isEmpty || n.length > 200) throw AppException('Give the project a name of 1 to 200 characters.');
    return n;
  }

  Future<int> createProject(String name) {
    final t = now();
    return db.insert('projects', {'uid': newUid(), 'name': _name(name), 'created_at': t, 'updated_at': t});
  }

  static Future<void> _touch(DatabaseExecutor db, int id) =>
      db.execute('UPDATE projects SET updated_at = ?, version = version + 1 WHERE id = ?', [now(), id]);

  Future<void> renameProject(int id, String name) => db.transaction((t) async {
    await t.update('projects', {'name': _name(name)}, where: 'id = ?', whereArgs: [id]);
    await _touch(t, id);
  });

  Future<int> duplicateProject(int id) async {
    final file = jsonDecode(await exportProject(id, 'RestoreAI Studio for Android')) as Json;
    final name = (file['project'] as Json)['name'] as String;
    (file['project'] as Json)['name'] = _name('${name.substring(0, min(name.length, 190))} (copy)');
    return _insert(file, newUid());
  }

  /// The files used by this project only, which the caller may delete.
  Future<List<String>> deleteProject(int id) => _remove('projects', id, 'project_id');
  Future<List<String>> removeMedia(int id) => _remove('media_files', id, 'id');

  Future<List<String>> _remove(String table, int id, String mediaKey) => db.transaction((t) async {
    final media = await t.query('media_files', where: '$mediaKey = ?', whereArgs: [id]);
    // The results go together with the photo or recording they were made from.
    final jobKey = table == 'projects' ? 'project_id' : 'media_id';
    final results = (await t.query(
      'restoration_jobs',
      where: '$jobKey = ?',
      whereArgs: [id],
    )).expand(jobFiles).toList();
    await t.delete('restoration_jobs', where: '$jobKey = ?', whereArgs: [id]);
    await t.delete(table, where: 'id = ?', whereArgs: [id]);
    if (table == 'media_files' && media.isNotEmpty) await _touch(t, media.first['project_id'] as int);
    final free = results;
    for (final m in media) {
      final used = await t.query('media_files', where: 'path = ?', whereArgs: [m['path']], limit: 1);
      if (used.isEmpty) free.add(m['path'] as String);
    }
    return free;
  });

  Future<int> addMedia(int project, String path, String kind, int size, Json info) => db.transaction((t) async {
    final id = await t.insert('media_files', {
      'project_id': project,
      'path': path,
      'kind': kind,
      'size_bytes': size,
      'width': info['width'],
      'height': info['height'],
      'info': kind == 'photo' ? null : jsonEncode(info),
      'added_at': now(),
    });
    await _touch(t, project);
    return id;
  });

  static Json job(Map<String, Object?> r) => {
    ...r,
    'params': jsonDecode(r['params'] as String),
    'stats': r['stats'] == null ? null : jsonDecode(r['stats'] as String),
  };

  /// The files a job has made.
  static Iterable<String> jobFiles(Map<String, Object?> r) {
    final stats = r['stats'];
    final before = ((stats is String ? jsonDecode(stats) : stats) as Map?)?['before'];
    return [?r['output_path'] as String?, ?before as String?];
  }

  /// All jobs, newest first.
  Future<List<Json>> jobs() async => (await db.query('restoration_jobs', orderBy: 'id DESC')).map(job).toList();

  /// [pc]: the paired PC or cloud server that does the work, or null for this device.
  /// [consent]: for the cloud, when the user agreed to send this file.
  Future<int> addJob(Json media, String type, Json params, {String? pc, String? consent}) => db.transaction((t) async {
    final id = await t.insert('restoration_jobs', {
      'project_id': media['project_id'],
      'media_id': media['id'],
      'type': type,
      'status': 'queued',
      'location': switch (pc) {
        null => ProcessingLocation.localAndroid,
        _ when consent != null => ProcessingLocation.cloud,
        _ => ProcessingLocation.localWindows,
      }.id,
      'device_id': pc,
      'params': jsonEncode(params),
      'source_path': media['path'],
      if (pc == null) 'provider': 'CPU',
      'created_at': now(),
    });
    if (consent != null) {
      await t.insert('cloud_jobs', {
        'job_id': id,
        'provider': 'restoreai_server',
        'remote_id': pc,
        'status': 'waiting',
        'consent_at': consent,
        'size_bytes': media['size_bytes'],
      });
    }
    await _touch(t, media['project_id'] as int);
    return id;
  });

  /// When the user agreed to send the file of this job to the cloud.
  Future<String?> consent(int job) async =>
      (await db.query('cloud_jobs', where: 'job_id = ?', whereArgs: [job])).firstOrNull?['consent_at'] as String?;

  Future<void> noteCloud(int job, Json values) =>
      db.update('cloud_jobs', values, where: 'job_id = ?', whereArgs: [job]);

  Future<void> updateJob(int id, Json values) => db.update(
    'restoration_jobs',
    {...values, if (values.containsKey('stats')) 'stats': values['stats'] == null ? null : jsonEncode(values['stats'])},
    where: 'id = ?',
    whereArgs: [id],
  );

  Future<void> deleteJob(int id) => db.delete('restoration_jobs', where: 'id = ?', whereArgs: [id]);

  Future<String> exportProject(int id, String writtenBy) async {
    final p = await project(id);
    Future<List<Json>> rows(String table) async =>
        (await db.query(table, where: 'project_id = ?', whereArgs: [id], orderBy: 'id')).map((r) => {...r}).toList();
    return const JsonEncoder.withIndent('  ').convert(
      projectFile(
        writtenBy: writtenBy,
        project: p,
        media: (p['media'] as List).cast(),
        settings: await rows('restoration_settings'),
        jobs: await rows('restoration_jobs'),
      ),
    );
  }

  /// Adds the project of a file. A project that is already here is never changed.
  Future<int> importProject(String text, {bool asCopy = false}) async {
    final file = parseProjectFile(text), p = file['project'] as Json;
    if ((await db.query('projects', where: 'uid = ?', whereArgs: [p['uid']])).isNotEmpty) {
      if (!asCopy) {
        throw AppException('The project "${p['name']}" is already on this device.', code: 'PROJECT_CONFLICT');
      }
      return _insert({
        ...file,
        'project': {...p, 'name': '${p['name']} (imported)'},
      }, newUid());
    }
    return _insert(file, p['uid'] as String);
  }

  Future<int> _insert(Json file, String uid) => db.transaction((t) async {
    final p = file['project'] as Json;
    final id = await t.insert('projects', {
      'uid': uid,
      'version': p['version'] is int ? p['version'] : 1,
      'name': p['name'],
      'notes': p['notes'] is String ? p['notes'] : '',
      'created_at': p['created_at'],
      'updated_at': now(),
    });
    final ids = <int?>[], used = <String>{};
    for (final m in (file['media'] as List).cast<Json>()) {
      if (!used.add(m['path'] as String)) {
        ids.add(null);
        continue;
      }
      ids.add(
        await t.insert('media_files', {
          'project_id': id,
          for (final k in ['path', 'kind', 'size_bytes', 'width', 'height']) k: m[k],
          'info': m['info'] == null ? null : jsonEncode(m['info']),
          'added_at': now(),
        }),
      );
    }
    for (final s in (file['settings'] as List).cast<Json>()) {
      await t.insert('restoration_settings', {
        'project_id': id,
        'job_type': s['job_type'],
        'params': jsonEncode(s['params']),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    for (final j in (file['jobs'] as List).cast<Json>()) {
      final at = j['media'] as int?;
      await t.insert('restoration_jobs', {
        'project_id': id,
        'media_id': at != null && at >= 0 && at < ids.length ? ids[at] : null,
        'progress': j['status'] == 'done' ? 1.0 : 0.0,
        'params': jsonEncode(j['params'] ?? const <String, dynamic>{}),
        'source_path': '${j['source_path'] ?? ''}',
        for (final k in ['type', 'status', 'location', 'output_path', 'created_at', 'finished_at']) k: j[k],
        'note': 'Made on ${file['written_by'] ?? 'another device'}.',
      });
    }
    return id;
  });

  Future<Object?> setting(String key) async {
    final r = await db.query('application_settings', where: 'key = ?', whereArgs: [key]);
    return r.isEmpty ? null : jsonDecode(r.single['value'] as String);
  }

  Future<void> setSetting(String key, Object? value) => db.insert('application_settings', {
    'key': key,
    'value': jsonEncode(value),
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> close() => db.close();
}
