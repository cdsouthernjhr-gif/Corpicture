import 'dart:convert';

import 'errors.dart';
import 'format.dart';

/// The project file both apps write and read. The contract is database/schemas/project.schema.json.
const projectFormat = 'restoreai-project', projectFormatVersion = 1;
const maxProjectFileBytes = 20 * 1024 * 1024;

Json projectFile({
  required String writtenBy,
  required Json project,
  required List<Json> media,
  required List<Json> settings,
  required List<Json> jobs,
}) {
  final place = {for (final (i, m) in media.indexed) m['id']: i};
  return {
    'format': projectFormat,
    'format_version': projectFormatVersion,
    'written_by': writtenBy,
    'project': {
      for (final k in ['uid', 'name', 'notes', 'version', 'created_at', 'updated_at']) k: project[k],
    },
    'media': [
      for (final m in media)
        {
          'name': fileName(m['path'] as String),
          for (final k in ['path', 'kind', 'size_bytes', 'width', 'height']) k: m[k],
          'info': m['info'] is String ? jsonDecode(m['info'] as String) : m['info'],
        },
    ],
    'settings': [
      for (final s in settings)
        {'job_type': s['job_type'], 'params': s['params'] is String ? jsonDecode(s['params'] as String) : s['params']},
    ],
    'jobs': [
      for (final j in jobs)
        if (const ['done', 'failed', 'cancelled'].contains(j['status']))
          {
            'media': place[j['media_id']],
            'params': j['params'] is String ? jsonDecode(j['params'] as String) : j['params'],
            for (final k in ['type', 'status', 'location', 'source_path', 'output_path', 'created_at', 'finished_at'])
              k: j[k],
          },
    ],
  };
}

/// Checks a project file before anything of it is used.
Json parseProjectFile(String text) {
  Never bad() => throw AppException(
    'This is not a RestoreAI project file, or it is damaged.',
    code: 'PROJECT_INVALID',
    fix: 'Export the project again.',
  );
  final Object? data;
  try {
    data = jsonDecode(text);
  } on FormatException {
    bad();
  }
  if (data is! Json || data['format'] != projectFormat || data['format_version'] is! int) bad();
  if ((data['format_version'] as int) > projectFormatVersion) {
    throw AppException('This project was made by a newer version of RestoreAI Studio.', code: 'PROJECT_INVALID');
  }
  final p = data['project'];
  if (p is! Json || p['uid'] is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(p['uid'] as String)) bad();
  if (p['name'] is! String || (p['name'] as String).trim().isEmpty || (p['name'] as String).length > 200) bad();
  if (p['created_at'] is! String || p['updated_at'] is! String) bad();
  List<Json> list(String key) {
    final v = data is Json ? data[key] ?? const <dynamic>[] : null;
    if (v is! List || v.any((e) => e is! Json)) bad();
    return v.cast<Json>();
  }

  final media = list('media'), settings = list('settings'), jobs = list('jobs');
  for (final m in media) {
    final ok =
        m['name'] is String &&
        m['path'] is String &&
        m['size_bytes'] is int &&
        const ['photo', 'video', 'audio'].contains(m['kind']) &&
        (m['width'] is int?) &&
        (m['height'] is int?) &&
        (m['info'] is Json?);
    if (!ok) bad();
  }
  for (final s in settings) {
    if (s['job_type'] is! String || s['params'] is! Json) bad();
  }
  for (final j in jobs) {
    final ok =
        j['type'] is String &&
        const ['done', 'failed', 'cancelled'].contains(j['status']) &&
        const ['LOCAL_ANDROID', 'LOCAL_WINDOWS', 'CLOUD'].contains(j['location']) &&
        (j['media'] is int?) &&
        (j['params'] is Json?) &&
        (j['output_path'] is String?) &&
        (j['finished_at'] is String?) &&
        j['created_at'] is String;
    if (!ok) bad();
  }
  return {...data, 'media': media, 'settings': settings, 'jobs': jobs};
}
