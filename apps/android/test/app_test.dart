import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:restoreai_android/app_state.dart';
import 'package:restoreai_android/device.dart';
import 'package:restoreai_android/main.dart';
import 'package:restoreai_android/restore.dart';
import 'package:restoreai_android/pages.dart';
import 'package:restoreai_android/store.dart';
import 'package:restoreai_database/restoreai_database.dart';
import 'package:restoreai_models/restoreai_models.dart';
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNoAAAAggCBd81ytgAAAABJRU5ErkJggg==',
);

List<List<String>> migrations() => [
  for (final f in migrationFiles) splitStatements(File('../../database/migrations/$f').readAsStringSync()),
];

class FakeDevice implements Device {
  FakeDevice(this.root);
  final String root;
  List<int> next = png;
  bool cancel = false;
  int count = 0;
  String? exported;

  @override
  Future<Json> folders() async => {'files': '$root/files', 'cache': '$root/cache', 'database': '$root/db'};
  @override
  Future<Json> capabilities() async => {
    'model': 'Test phone', 'android': '15', 'api': 35, 'chip': null, 'abi': 'arm64-v8a', 'cores': 8, //
    'ram_bytes': 8e9, 'ram_free_bytes': 3e9, 'low_ram_device': false, 'disk_free_bytes': 5e10, 'disk_bytes': 1e11,
    'battery_percent': 80, 'charging': false, 'power_saver': false, 'thermal_status': 0,
  };
  @override
  Future<List<Json>> pick(List<String> types, {bool multiple = false}) async => cancel ? [] : [await importUri('')];
  @override
  Future<Json> importUri(String uri) async {
    final f = File('$root/files/Originals/${count++}/grandma.png')..createSync(recursive: true);
    f.writeAsBytesSync(next);
    return {'path': f.path, 'name': 'grandma.png', 'size': next.length};
  }

  @override
  Future<Json> mediaInfo(String path, String kind) async {
    if (File(path).lengthSync() < 20) throw AppException('This photo cannot be opened.', code: 'FILE_DAMAGED');
    return {'width': 800, 'height': 600, if (kind != 'photo') 'seconds': 12.5, if (kind == 'audio') 'audio': 'raw'};
  }

  @override
  Future<String> thumbnail(String path, String to) async => throw AppException('no picture');
  @override
  Future<Json> export(String path, String name, String mime) async {
    exported = utf8.decode(File(path).readAsBytesSync(), allowMalformed: true);
    return {'name': name, 'uri': 'content://x/1'};
  }

  // The queue of Android: tests send the reports themselves.
  final reports = StreamController<Json>.broadcast(sync: true);
  final known = <String, Json>{};
  final specs = <String, Json>{};
  final calls = <String>[];
  AppException? refuse;

  @override
  Future<List<Json>> jobs() async => known.values.toList();
  @override
  Stream<Json> get changes => reports.stream;
  @override
  Future<void> startJob(String name, Json spec) async {
    if (refuse != null) throw refuse!;
    calls.add('start');
    specs[name] = jsonDecode(jsonEncode(spec)) as Json;
    known[name] = {'id': name, 'status': 'queued', 'progress': 0.0};
  }

  @override
  Future<void> stopJob(String name, {bool keep = false}) async => calls.add(keep ? 'pause' : 'cancel');
  @override
  Future<void> forgetJob(String name) async {
    calls.add('forget');
    known.remove(name);
  }

  // Windows PCs
  List<Json> paired = [];
  AppException? pcProblem;
  String? link = 'restoreai://pair?x';
  bool cloud = false; // the paired place is a cloud server

  @override
  Future<void> deleteCloud(String id) async => calls.add('delete $id');

  @override
  Future<String?> scan() async => link;
  @override
  Future<List<Json>> pcs() async => paired;
  @override
  Future<List<Json>> searchPcs() async => [
    {'id': 'aa', 'name': 'STUDIO-PC', 'host': '192.168.1.20', 'port': 47653},
  ];
  @override
  Future<Json> pairBegin({String? link, String? host, int? port}) async {
    calls.add('begin ${link ?? '$host:$port'}');
    return {'id': 'aa', 'name': 'STUDIO-PC', 'cloud': cloud};
  }

  @override
  Future<void> pairFinish(String? code) async {
    calls.add('finish $code');
    paired = [
      {'id': 'aa', 'name': 'STUDIO-PC', 'host': '192.168.1.20', 'port': 47653, 'cloud': cloud},
    ];
  }

  @override
  Future<Json> aboutPc(String id) async => pcProblem != null
      ? throw pcProblem!
      : {
          'name': 'STUDIO-PC',
          'free_bytes': 5e10,
          'cloud': cloud
              ? {
                  'used_seconds': 0, 'left_seconds': 3600, 'minutes_per_month': 60, 'jobs': 0, 'price_per_hour': 0.5, //
                  'currency': 'USD', 'keep_hours': 24,
                }
              : null,
          'functions': {
            'photo_face': {
              'ready': false,
              'missing': ['GFPGAN 1.4'],
            },
          },
        };
  Json answer = {};
  final asked = <Json>[];
  @override
  Future<Json> planPc(String id, Json work) async {
    asked.add(work);
    if (pcProblem != null) throw pcProblem!;
    return {
      'problem': null, 'seconds': null, 'basis': null, 'ram_bytes': 1e9, 'ram_free_bytes': 9e9, //
      'disk_free_bytes': 1e11, 'cpu_percent': 3.0, 'waiting': 0, ...answer,
    };
  }

  double speed = 10; // seconds for a million pixels
  @override
  Future<double> speedTest(String asset) async {
    calls.add('speed $asset');
    return speed;
  }

  @override
  Future<bool> removePc(String id) async {
    paired = [];
    return pcProblem == null;
  }

  void report(String name, String status, double progress, [Json more = const {}]) {
    known[name] = {'id': name, 'status': status, 'progress': progress, ...more};
    reports.add(known[name]!);
  }
}

class FakeSound implements Sound {
  @override
  Future<void> open(String path) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  Stream<void> get ended => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

extension on WidgetTester {
  /// The bar of waiting work never stops moving, so pumpAndSettle would not end.
  Future<void> calm() async {
    for (var i = 0; i < 6; i++) {
      await pump(const Duration(milliseconds: 200));
    }
  }
}

void main() {
  late Directory root;
  late FakeDevice device;
  Future<Store> open(String folder) => Store.open(folder, migrations(), factory: databaseFactoryFfiNoIsolate);
  AppState newState() =>
      AppState(device, open, () async => androidModels(File('../../models/manifest.json').readAsStringSync()))
        ..newSound = FakeSound.new;

  /// Lets the answers to a report reach the database.
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));

  File result(String name) => File('${root.path}/files/Results/$name')
    ..createSync(recursive: true)
    ..writeAsBytesSync(png);

  setUp(() {
    root = Directory.systemTemp.createTempSync('restoreai');
    device = FakeDevice(root.path);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('the app has every migration of the engine', () {
    final names = Directory('../../database/migrations').listSync().map((f) => p.basename(f.path)).toList()..sort();
    expect(migrationFiles, names);
    // Each must also be packed into the app, or it cannot start on a phone.
    final packed = [
      for (final f in ['pubspec.yaml', '../../database/pubspec.yaml']) File(f).readAsStringSync(),
    ].join();
    expect(names.where((n) => !packed.contains(n)), isEmpty);
  });

  test('projects and media are kept after a restart, and only copies are deleted', () async {
    var s = newState();
    await s.start();
    expect(s.error, null);
    final id = await s.createProject('  Family  ');
    expect(await s.import('photo', into: id), startsWith('Added: 1'));
    await s.store.close();

    s = newState();
    await s.start();
    expect(s.projects.single['name'], 'Family');
    await s.openProject(id);
    final m = (s.project!['media'] as List).single as Json;
    expect((m['width'], m['kind'], m['missing']), (800, 'photo', false));

    // A copy of the project uses the same file, so the file stays until both are gone.
    await s.duplicateProject(id);
    await s.deleteProject(id);
    expect(File(m['path'] as String).existsSync(), true);
    await s.deleteProject(s.projects.single['id'] as int);
    expect(File(m['path'] as String).existsSync(), false);

    // A file outside the folder of the app is never deleted.
    final outside = File('${root.path}/outside.png')..writeAsBytesSync(png);
    final other = await s.createProject('Other');
    await s.store.addMedia(other, outside.path, 'photo', 60, {});
    await s.deleteProject(other);
    expect(outside.existsSync(), true);
    await s.store.close();
  });

  test('damaged media is refused and leaves nothing behind', () async {
    final s = newState();
    await s.start();
    device.next = [1, 2, 3];
    await expectLater(s.import('photo'), throwsA(isA<AppException>()));
    expect(s.importing, false);
    expect(s.projects, isEmpty);
    expect(Directory('${root.path}/files/Originals').listSync(), isEmpty);
    device.cancel = true;
    expect(await s.import('photo'), null);
    await s.store.close();
  });

  test('project files go out and come back', () async {
    final s = newState();
    await s.start();
    await s.import('video');
    final id = s.projects.single['id'] as int;
    expect(await s.exportProject(id), contains('Download/RestoreAI'));
    final text = device.exported!;
    // The Python tests import the saved example. It must look like what the app writes now.
    if (Platform.environment['UPDATE_EXAMPLES'] == '1') {
      File('../../tests/data/android_project.json').writeAsStringSync(text.replaceAll(root.path, '/data/user/0/app'));
    }
    final now = jsonDecode(text) as Json;
    final saved = jsonDecode(File('../../tests/data/android_project.json').readAsStringSync()) as Json;
    expect(now.keys, saved.keys);
    expect((now['project'] as Json).keys, (saved['project'] as Json).keys);
    expect(((now['media'] as List).single as Json).keys, ((saved['media'] as List).single as Json).keys);
    await expectLater(
      s.importProject(text),
      throwsA(isA<AppException>().having((e) => e.code, 'code', 'PROJECT_CONFLICT')),
    );
    await s.importProject(text, asCopy: true);
    expect(s.projects.length, 2);
    await s.deleteProject(id);
    await s.importProject(text);
    expect(s.projects.map((x) => x['uid']).toSet().length, 2);

    // The next import takes the bytes of whatever was chosen.
    device.next = [0xff, 0xfe, 0, 1];
    await expectLater(s.pickProjectFile(), throwsA(isA<AppException>()));
    device.next = utf8.encode('{}');
    final bad = (await s.pickProjectFile())!;
    await expectLater(s.importProject(bad), throwsA(isA<AppException>()));
    await s.store.close();
  });

  test('a project file of the Windows app can be opened', () async {
    final s = newState();
    await s.start();
    await s.importProject(File('../../tests/data/windows_project.json').readAsStringSync());
    final m = (s.project!['media'] as List).cast<Json>();
    expect(m.first['missing'], true);
    expect(s.projects.single['name'], 'Family album');
    await s.store.close();
  });

  test('a damaged database is replaced by the backup', () async {
    var s = newState();
    await s.start();
    await s.createProject('One');
    await s.store.close();
    // The backup of the first start is empty; make a newer one that has the project.
    final db = File('${root.path}/db/restoreai.db');
    db.copySync('${root.path}/db/backups/${now().split('T').first}.db');
    db.writeAsBytesSync(List.filled(8000, 7));
    s = newState();
    await s.start();
    expect(s.error, null);
    expect(s.notice, contains('backup'));
    expect(s.projects.single['name'], 'One');
    expect(Directory('${root.path}/db').listSync().where((f) => f.path.contains('.damaged-')), hasLength(1));
    await s.store.close();
  });

  test('a database of a newer version is left alone', () async {
    final s = newState();
    await s.start();
    await s.store.db.execute('PRAGMA user_version = 99');
    await s.store.close();
    final before = File('${root.path}/db/restoreai.db').readAsBytesSync();
    final again = newState();
    await again.start();
    expect(again.error, contains('newer version'));
    expect(File('${root.path}/db/restoreai.db').readAsBytesSync(), before);
  });

  test('cleaning removes only what nothing uses', () async {
    final s = newState();
    await s.start();
    await s.import('photo');
    await device.importUri(''); // left by a crash
    File('${root.path}/cache/thumbnails/1.jpg').createSync(recursive: true);
    expect(await s.cleanUp(), startsWith('Freed'));
    expect(Directory('${root.path}/files/Originals').listSync(), hasLength(1));
    expect(s.media['photo']!.single['missing'], false);
    await s.store.close();
  });

  test('work is started, followed, finished and deleted', () async {
    final s = newState();
    await s.start();
    await s.import('photo');
    final photo = s.media['photo']!.single;
    final id = await s.restore(photo, 'photo_upscale', {'scale': 2});
    final name = device.specs.keys.single, spec = device.specs.values.single;
    expect((spec['type'], spec['source']), ('photo_upscale', photo['path']));
    expect((spec['model'] as Json)['asset'], 'packages/restoreai_models/bundled/realesr-general-x4v3.onnx');
    device.report(name, 'running', 0.4, {'eta': 20});
    await settle();
    expect((s.jobs.single['status'], s.jobs.single['progress'], s.jobs.single['eta']), ('running', 0.4, 20));
    final out = result('grandma_x2.png');
    device.report(name, 'done', 1, {
      'output_path': out.path,
      'stats': {'seconds': 3.5},
    });
    await settle();
    expect(s.jobs.single['status'], 'done');
    expect(device.known, isEmpty); // the working files are deleted
    // The state is in the database, not only in the memory.
    expect((await s.store.jobs()).single['stats'], {'seconds': 3.5});

    final next = await s.continueWith(s.jobs.single);
    expect(next['path'], isNot(out.path));
    expect(s.media['photo'], hasLength(2));
    await s.cleanUp();
    expect(out.existsSync(), true);
    expect(await s.exportResult(s.jobs.single), contains('grandma_x2.png'));
    await s.removeMedia(photo['id'] as int);
    expect(out.existsSync(), false);
    expect(s.jobs, isEmpty);
    expect(File(next['path'] as String).existsSync(), true);
    expect(id, 1);
    await s.store.close();
  });

  test('work that went on without the app is taken over at the next start', () async {
    var s = newState();
    await s.start();
    await s.import('photo');
    final photo = s.media['photo']!.single;
    for (var i = 0; i < 3; i++) {
      await s.restore(photo, 'photo_upscale', {'scale': 2});
    }
    final names = device.specs.keys.toList();
    await s.store.close();
    s.dispose();
    device.known[names[0]] = {
      'id': names[0], 'status': 'done', 'progress': 1.0, 'output_path': result('a.png').path, //
    };
    device.known[names[1]] = {'id': names[1], 'status': 'interrupted', 'progress': 0.5, 'note': 'battery'};
    device.known.remove(names[2]);
    device.known['job-77-1'] = {'id': 'job-77-1', 'status': 'interrupted', 'progress': 0.1};
    s = newState();
    await s.start();
    expect(s.jobs.map((j) => j['status']), ['interrupted', 'interrupted', 'done']);
    expect(s.jobs[1]['note'], 'battery');
    expect(device.known.keys, [names[1]]);

    await s.resumeJob(s.jobs[1]);
    expect(s.jobs[1]['status'], 'queued');
    expect(device.specs.keys, names); // the same name, so the working files are used again
    await s.pauseJob(s.jobs[1]);
    expect(device.calls.last, 'pause');
    device.report(names[1], 'interrupted', 0.6);
    await settle();
    await s.cancelJob(s.jobs[1]);
    expect(s.jobs[1]['status'], 'cancelled');

    // Refused work is not shown as running.
    device.refuse = AppException('no', code: 'DEVICE_ERROR');
    await expectLater(s.restore(photo, 'photo_upscale', {'scale': 1}), throwsA(isA<AppException>()));
    expect(s.jobs.first['status'], 'failed');
    await s.store.close();
  });

  test('a model is needed, downloaded from the address in the list, and deleted', () async {
    final s = newState();
    await s.start();
    await s.import('photo');
    final m = s.modelFor('photo_repair');
    expect(m['ready'], false);
    await expectLater(
      s.restore(s.media['photo']!.single, 'photo_repair', {'strokes': <Json>[]}),
      throwsA(isA<AppException>().having((e) => e.code, 'code', 'MODEL_NOT_INSTALLED')),
    );
    expect(device.calls, isNot(contains('start')));
    await s.downloadModel(m);
    final spec = device.specs['model-lama-opencv']!['params'] as Json;
    expect(spec['url'], startsWith('https://huggingface.co/'));
    expect((spec['sha256'] as String).length, 64);
    device.report('model-lama-opencv', 'running', 0.3);
    await settle();
    expect((m['job'] as Json)['progress'], 0.3);
    device.report('model-lama-opencv', 'failed', 0.3, {'error': 'No internet'});
    await settle();
    expect((m['job'], m['error']), (null, 'No internet'));
    File('${root.path}/files/Models/lama-opencv.onnx').createSync(recursive: true);
    device.report('model-lama-opencv', 'done', 1);
    await settle();
    expect(m['ready'], true);
    await s.deleteModel(m);
    expect(m['ready'], false);
    // 8 GB is enough; a small phone gets a warning before the download.
    expect(s.warning(m), null);
    s.capabilities = {'ram_bytes': 2e9};
    expect(s.warning(m), contains('may not work'));
    await s.store.close();
  });

  testWidgets('a photo is enlarged and repaired from the screen', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = newState();
    await tester.runAsync(() async {
      await s.start();
      await s.import('photo');
      File('${root.path}/files/Models/lama-opencv.onnx').createSync(recursive: true);
      device.report('model-lama-opencv', 'done', 1);
      await settle();
    });
    Future<void> settled() async {
      await tester.runAsync(settle);
      await tester.calm();
    }

    await tester.pumpWidget(RestoreApp(s));
    await tester.tap(find.text('Photo'));
    await tester.calm();
    await tester.tap(find.text('grandma.png'));
    await tester.calm();

    await tester.tap(find.text('Enlarge or clean'));
    await tester.calm();
    await tester.tap(find.text('Four times as large'));
    await tester.pump();
    await tester.tap(find.text('Start'));
    await settled();
    expect(find.text('Recommended: This phone'), findsOneWidget);
    expect(find.textContaining('from a short speed test'), findsOneWidget); // 0.48 million pixels, 10 s each
    expect(find.text('Cloud'), findsOneWidget);
    await tester.tap(find.text('Use recommended'));
    await settled();
    expect(device.specs.values.last['params'], {'scale': 4});
    expect(find.text('Upscale 4x'), findsOneWidget);
    await tester.runAsync(() async {
      device.report(device.specs.keys.last, 'done', 1, {'output_path': result('big.png').path});
      await settle();
    });
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CompareView), findsOneWidget);
    expect(find.text('Save in Downloads'), findsOneWidget);

    await tester.tap(find.text('Repair damage'));
    await tester.calm();
    final at = tester.getCenter(find.byType(MaskPainter));
    // Two fingers zoom and must not leave a mark.
    final one = await tester.startGesture(at), two = await tester.startGesture(at + const Offset(40, 0));
    await two.moveBy(const Offset(60, 0));
    await one.up();
    await two.up();
    await tester.pump();
    final painter = tester.widget<MaskPainter>(find.byType(MaskPainter));
    expect(painter.strokes, isEmpty);
    await tester.dragFrom(at, const Offset(50, 0));
    await tester.pump();
    expect(painter.strokes, hasLength(1));
    // Zoomed 2.5 times: 50 pixels on the screen are 40 in this photo of 800 on 400.
    expect(painter.strokes.single.points.last.dx - painter.strokes.single.points.first.dx, closeTo(40, 12));
    await tester.tap(find.text('Repair the marked places'));
    await settled();
    expect(find.text('Not known before the first time'), findsOneWidget);
    await tester.tap(find.text('Use recommended'));
    await settled();
    final spec = device.specs.values.last;
    expect((spec['model'] as Json)['path'], endsWith('Models/lama-opencv.onnx'));
    expect(((spec['params'] as Json)['strokes'] as List).single['erase'], false);

    // Color needs a download, and asks first.
    await tester.ensureVisible(find.text('Add color'));
    await tester.tap(find.text('Add color'));
    await tester.calm();
    expect(find.textContaining('135 MB from huggingface.co'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.calm();
    expect(device.specs.keys, isNot(contains('model-ddcolor-tiny-fp16')));
    await tester.runAsync(s.store.close);
  });

  testWidgets('a recording is previewed and restored from the screen', (tester) async {
    tester.view.physicalSize = const Size(400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = newState();
    await tester.runAsync(() async {
      await s.start();
      await s.import('audio');
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(listenable: s, builder: (_, _) => SoundPanel(s, s.media['audio']!.single)),
          ),
        ),
      ),
    );
    await tester.calm();
    await tester.tap(find.text('Music'));
    await tester.tap(find.text('Remove mains hum if there is any'));
    await tester.pump();
    Future<void> press(String text) async {
      await tester.tap(find.text(text));
      await tester.runAsync(settle);
      await tester.pump();
    }

    await press('Preview 15 seconds');
    var spec = device.specs.values.last;
    expect(spec['model'], null); // no AI for music
    expect(((spec['params'] as Json)['sound'] as Json)['hum'], -1);
    await tester.runAsync(() async {
      device.report(device.specs.keys.last, 'done', 1, {
        'output_path': result('p.wav').path,
        'stats': {
          'before': result('o.wav').path,
          'length': 12.5,
          'peaks': [0.1, 0.5],
          'peaks_after': [0.1, 0.4],
        },
      });
      await settle();
    });
    await tester.calm();
    final compare = tester.widget<SoundCompare>(find.byType(SoundCompare));
    expect([compare.before, compare.after], [endsWith('o.wav'), endsWith('p.wav')]);
    await press('Speech');
    await press('Restore recording');
    await tester.calm();
    await press('Use recommended');
    await tester.calm();
    spec = device.specs.values.last;
    expect((spec['type'], (spec['model'] as Json)['ram_mb']), ('audio_restore', 250));
    // A new preview replaces the old one and its files.
    await press('Preview 15 seconds');
    expect(File('${root.path}/files/Results/p.wav').existsSync(), false);
    expect(s.jobs.where((j) => j['type'] == 'audio_preview'), hasLength(1));
    await tester.runAsync(s.store.close);
  });

  for (final (name, size) in [('phone', const Size(360, 720)), ('tablet', const Size(1100, 800))]) {
    testWidgets('every page opens on a $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final s = newState();
      await tester.runAsync(() async {
        await s.start();
        await s.import('photo');
        await s.import('video');
      });
      await tester.pumpWidget(RestoreApp(s));
      for (final (entry, title) in [
        ('Photo', 'Photos'),
        ('Video', 'Videos'),
        ('Audio', 'No audio yet.'),
        ('Projects', 'Search projects'),
        ('Devices', 'Test phone'),
        ('Settings', 'Privacy'),
        ('Home', 'Recent projects'),
      ]) {
        final button = find.byTooltip(entry).evaluate().isEmpty ? find.text(entry).last : find.byTooltip(entry).first;
        await tester.tap(button);
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(title), findsWidgets, reason: entry);
        expect(tester.takeException(), isNull, reason: entry);
      }
      final tile = find.widgetWithText(ListTile, 'grandma').first;
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(find.text('grandma.png'), findsOneWidget);
      await tester.tap(find.text('grandma.png'));
      await tester.pumpAndSettle();
      expect(find.text('800 × 600'), findsOneWidget);
      expect(find.textContaining('This video has no sound.'), findsOneWidget);
      await tester.runAsync(s.store.close);
    });
  }

  test('errors of Android reach the user', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('restoreai/device');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'DISK_FULL', message: 'There is not enough free space.'),
    );
    await expectLater(Device().importUri('x'), throwsA(isA<AppException>().having((e) => e.code, 'code', 'DISK_FULL')));
  });

  test('work goes to the paired PC and comes back', () async {
    final s = newState();
    await s.start();
    await s.import('photo');
    await s.pair(code: 'ABCD2345');
    await settle();
    expect(s.pcAbout['aa']!['free_bytes'], 5e10);
    await s.setWhere('aa');
    await s.restore(s.media['photo']!.single, 'photo_face', {
      'strength': 0.5,
    }, pc: 'aa'); // no model for this on the phone
    final name = device.specs.keys.single, spec = device.specs.values.single;
    expect((spec['type'], spec['work'], spec['kind'], spec['pc']), ('pc_job', 'photo_face', 'photo', 'aa'));
    expect(spec['params'], {'strength': 0.5});
    device.report(name, 'running', 0.5, {'note': 'Sending to the PC'});
    await settle();
    expect((s.jobs.single['note'], AppState.canPause(s.jobs.single)), ('Sending to the PC', true));
    device.report(name, 'interrupted', 0.5);
    await settle();
    await s.resumeJob(s.jobs.single);
    expect(device.specs.keys, [name]); // the same name, so the PC goes on with the same work
    device.report(name, 'done', 1, {
      'output_path': result('grandma_faces.png').path,
      'stats': {'seconds': 9.0},
    });
    await settle();
    expect((s.jobs.single['status'], s.jobs.single['location']), ('done', 'LOCAL_WINDOWS'));

    // Sound settings have another form on the PC, and a preview is always made here.
    await s.import('audio');
    await s.restore(s.media['audio']!.single, 'audio_restore', {'sound': defaultSound}, pc: 'aa');
    expect((device.specs.values.last['params'] as Json)['noise'], 'speech');
    device.pcProblem = AppException('The PC does not answer.', code: 'PC_UNREACHABLE');
    expect(await s.removePc(s.pcs.single), contains('remove this phone there too'));
    expect(s.where, AppState.automatic);
    expect(s.pcs, isEmpty);
    expect(device.calls, contains('cancel')); // its unfinished work
    await s.store.close();
  });

  testWidgets('a PC is paired by QR code or by typing, and chosen for a photo', (tester) async {
    tester.view.physicalSize = const Size(400, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = newState();
    await tester.runAsync(() async {
      await s.start();
      await s.import('photo');
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(listenable: s, builder: (_, _) => DevicesPage(s)),
        ),
      ),
    );
    await tester.scrollUntilVisible(find.text('Scan the QR code'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Scan the QR code'));
    await tester.pumpAndSettle();
    expect(find.text('Pair with "STUDIO-PC"?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(device.calls, isNot(contains('finish null'))); // nothing is paired without the user's yes

    await tester.tap(find.text('Use a code instead'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('192.168.1.20'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'abcd 2345');
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();
    expect(device.calls, containsAllInOrder(['begin 192.168.1.20:47653', 'finish abcd 2345']));
    expect(find.textContaining('Connected, '), findsOneWidget);

    await tester.pumpWidget(MaterialApp(home: MediaDetails(s, s.media['photo']!.single)));
    await tester.pump();
    // Faces are only possible on the PC, which lacks the model: the reason is shown and nothing starts.
    device.answer = {'problem': 'The PC needs the GFPGAN 1.4 model for this.'};
    await tester.tap(find.text('Restore faces'));
    await tester.calm();
    await tester.tap(find.text('Start'));
    await tester.runAsync(settle);
    await tester.calm();
    expect(find.text('No place can do this now'), findsOneWidget);
    expect(find.text('The PC needs the GFPGAN 1.4 model for this.'), findsOneWidget);
    expect(find.text('Use recommended'), findsNothing);
    device.answer = {};
    await tester.tap(find.text('Cancel'));
    await tester.calm();
    expect(device.specs, isEmpty);
    // Now it can, and only the user's yes sends the photo.
    await tester.tap(find.text('Start'));
    await tester.runAsync(settle);
    await tester.calm();
    expect(find.text('Recommended: STUDIO-PC'), findsOneWidget);
    await tester.tap(find.text('Use recommended'));
    await tester.runAsync(settle);
    await tester.calm();
    expect((device.specs.values.single['type'], device.specs.values.single['pc']), ('pc_job', 'aa'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(s.store.close);
  });

  testWidgets('a file goes to the cloud only after the user agreed, each time', (tester) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    device.cloud = true;
    final s = newState();
    await tester.runAsync(() async {
      await s.start();
      await s.import('photo');
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(listenable: s, builder: (_, _) => DevicesPage(s)),
        ),
      ),
    );
    await tester.scrollUntilVisible(find.text('Connect a server'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('never sent to the internet'), findsOneWidget);
    await tester.tap(find.text('Connect a server'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'studio.example.com:4000');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.textContaining('not a PC in your home'), findsOneWidget);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'abcd2345');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(device.calls, containsAllInOrder(['begin studio.example.com:4000', 'finish abcd2345']));
    expect(find.text('60 minutes a month'), findsOneWidget);

    final photo = s.media['photo']!.single;
    await tester.runAsync(
      () => expectLater(s.restore(photo, 'photo_face', {}, pc: 'aa'), throwsA(isA<AppException>())),
    );
    device.answer = {'cost': 0.004, 'currency': 'USD', 'seconds': 30, 'basis': 'history'};
    await tester.pumpWidget(MaterialApp(home: MediaDetails(s, photo)));
    await tester.pump();
    await tester.tap(find.text('Restore faces'));
    await tester.calm();
    Future<void> start() async {
      await tester.tap(find.text('Start'));
      await tester.runAsync(settle);
      await tester.calm();
      expect(find.text('Recommended: STUDIO-PC'), findsOneWidget);
      expect(find.text('None of your own devices can do this now.'), findsOneWidget);
      await tester.tap(find.text('Use recommended'));
      await tester.calm();
      expect(find.text('Less than 0.01 USD'), findsOneWidget);
    }

    await start();
    await tester.tap(find.text('Do not send'));
    await tester.calm();
    expect(device.specs, isEmpty);
    await start();
    await tester.tap(find.text('Send and process'));
    await tester.runAsync(settle);
    await tester.calm();
    final job = s.jobs.first;
    expect((device.specs.values.single['consent'] != null, job['location']), (true, 'CLOUD'));
    await tester.runAsync(() async {
      // A pause needs no new consent, a failure does.
      device.report(device.specs.keys.single, 'interrupted', 0.5);
      await settle();
      await s.resumeJob(s.jobs.first);
      device.report(device.specs.keys.single, 'failed', 0.5, {'error': 'x', 'error_code': 'PROCESSING_FAILED'});
      await settle();
      await expectLater(s.resumeJob(s.jobs.first), throwsA(isA<AppException>()));
      expect(await s.deleteCloudData(), contains('deleted'));
      expect(await s.removePc(s.cloud!), null);
    });
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(s.store.close);
  });

  test('the router learns from finished work, and the choice is kept', () async {
    var s = newState();
    await s.start();
    await s.import('photo');
    final photo = s.media['photo']!.single;
    Future<WorkPlace> phone() async => (await s.plan(photo, 'photo_upscale', {'scale': 2})).best!;
    expect((await phone()).seconds, closeTo(4.8, 0.01));
    expect((await phone()).measured, 'test');
    expect(device.calls.where((c) => c.startsWith('speed')), hasLength(1)); // measured once
    Future<void> work(double seconds, {bool paused = false}) async {
      final id = await s.restore(photo, 'photo_upscale', {'scale': 2});
      final name = device.specs.keys.last;
      device.report(name, 'running', 0.1);
      await settle();
      if (paused) {
        device.report(name, 'interrupted', 0.5);
        await settle();
        await s.resumeJob(s.jobs.firstWhere((j) => j['id'] == id));
        device.report(name, 'running', 0.5);
        await settle();
      }
      device.report(name, 'done', 1, {
        'output_path': result('r$id.png').path,
        'stats': {'seconds': seconds},
      });
      await settle();
      await s.deleteJob(s.jobs.firstWhere((j) => j['id'] == id));
    }

    await work(96);
    expect((await phone()).seconds, closeTo(96, 0.01));
    expect((await phone()).measured, 'history');
    await work(1, paused: true); // half of the work says nothing about the whole
    expect((await phone()).seconds, closeTo(96, 0.01));

    await s.pair(code: 'ABCD2345');
    device.answer = {'seconds': 6.0, 'basis': 'history'};
    final plan = await s.plan(photo, 'photo_upscale', {'scale': 2});
    expect(plan.reasons.first, startsWith('It is faster'));
    expect(plan.best!.pc, 'aa');
    expect(device.asked.last.toString(), isNot(contains('grandma')));
    device.pcProblem = AppException('The PC does not answer.', code: 'PC_UNREACHABLE');
    final alone = await s.plan(photo, 'photo_upscale', {'scale': 2});
    expect((alone.best!.pc, alone.others.first.blocked), (null, 'The PC does not answer.'));

    await s.setWhere('aa');
    await s.store.close();
    s = newState();
    await s.start();
    expect(s.where, 'aa');
    device.paired = [];
    await s.store.close();
    s = newState();
    await s.start();
    expect(s.where, AppState.automatic); // the PC is gone
    await s.store.close();
  });

  test('a report that comes while the app closes is still noted', () async {
    var s = newState();
    await s.start();
    await s.import('photo');
    await s.restore(s.media['photo']!.single, 'photo_upscale', {'scale': 2});
    device.report(device.specs.keys.last, 'interrupted', 0.5);
    await s.close();
    s = newState();
    await s.start();
    expect(s.jobs.single['status'], 'interrupted');
    await s.close();
  });
}
