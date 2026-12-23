import 'dart:convert';

import 'package:shared_core/shared_core.dart';
import 'package:test/test.dart';

void main() {
  final good = projectFile(
    writtenBy: 'test',
    project: {
      'uid': '0123456789abcdef0123456789abcdef', 'name': 'A', 'notes': '', 'version': 1, //
      'created_at': '2026-01-01', 'updated_at': '2026-01-01',
    },
    media: [
      {'id': 7, 'path': r'C:\a\b.jpg', 'kind': 'photo', 'size_bytes': 5, 'width': 1, 'height': 2, 'info': null},
    ],
    settings: [
      {'job_type': 'photo_edit', 'params': '{"rotate": 90}'},
    ],
    jobs: [
      for (final status in ['done', 'running'])
        {
          'type': 'photo_edit', 'status': status, 'media_id': 7, 'params': '{}', 'location': 'LOCAL_WINDOWS', //
          'source_path': 'x', 'output_path': null, 'created_at': '2026-01-01', 'finished_at': null,
        },
    ],
  );
  Json changed(void Function(Json) change) {
    final copy = jsonDecode(jsonEncode(good)) as Json;
    change(copy);
    return copy;
  }

  test('a project file survives the round trip', () {
    final back = parseProjectFile(jsonEncode(good));
    expect(back, jsonDecode(jsonEncode(good)));
    expect((back['media'] as List).single['name'], 'b.jpg');
    expect((back['jobs'] as List).single['media'], 0, reason: 'unfinished jobs stay on their device');
  });

  test('wrong files are refused', () {
    for (final (i, change) in <void Function(Json)>[
      (f) => f['format'] = 'other',
      (f) => f['format_version'] = 2,
      (f) => f['project'] = null,
      (f) => (f['project'] as Json)['uid'] = "x' OR 1=1",
      (f) => (f['project'] as Json)['name'] = ' ',
      (f) => f['media'] = {},
      (f) => (f['media'] as List).first['kind'] = 'program',
      (f) => (f['media'] as List).first['size_bytes'] = '5',
      (f) => (f['settings'] as List).first['params'] = 4,
      (f) => (f['jobs'] as List).first['status'] = 'running',
      (f) => (f['jobs'] as List).first['location'] = 'MOON',
    ].indexed) {
      expect(() => parseProjectFile(jsonEncode(changed(change))), throwsA(isA<AppException>()), reason: '$i');
    }
    for (final text in ['', '[]', '{', '"x"', 'null']) {
      expect(() => parseProjectFile(text), throwsA(isA<AppException>()), reason: text);
    }
  });

  test('sizes and times are readable', () {
    expect([fileSize(500), fileSize(2.5e6), fileSize(3e9)], ['1 KB', '2.5 MB', '3.0 GB']);
    expect([shortTime(30), shortTime(600), shortTime(7200)], ['30 s', '10 min', '2.0 h']);
    expect(ProcessingLocation.byId('CLOUD'), ProcessingLocation.cloud);
  });
}
