import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:restoreai_android/app_state.dart';
import 'package:restoreai_android/device.dart';
import 'package:restoreai_android/main.dart';
import 'package:restoreai_android/store.dart';
import 'package:restoreai_database/restoreai_database.dart';
import 'package:shared_core/shared_core.dart';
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
    return {'width': 800, 'height': 600, if (kind == 'video') 'seconds': 12.5};
  }

  @override
  Future<String> thumbnail(String path, String to) async => throw AppException('no picture');
  @override
  Future<Json> export(String path, String name, String mime) async {
    exported = File(path).readAsStringSync();
    return {'name': name, 'uri': 'content://x/1'};
  }
}

void main() {
  late Directory root;
  late FakeDevice device;
  Future<Store> open(String folder) => Store.open(folder, migrations(), factory: databaseFactoryFfiNoIsolate);
  AppState newState() => AppState(device, open);

  setUp(() {
    root = Directory.systemTemp.createTempSync('restoreai');
    device = FakeDevice(root.path);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('the app has every migration of the engine', () {
    final names = Directory('../../database/migrations').listSync().map((f) => p.basename(f.path)).toList()..sort();
    expect(migrationFiles, names);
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
      expect(find.text('Restoring on Android is not built yet.'), findsOneWidget);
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
}
