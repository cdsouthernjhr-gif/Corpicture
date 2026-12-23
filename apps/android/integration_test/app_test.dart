import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:restoreai_android/app_state.dart';
import 'package:restoreai_android/main.dart';
import 'package:shared_core/shared_core.dart';

import 'samples.dart';

/// Port and token of a real Windows backend next to the emulator, see tests/bridge_pc.sh.
const _pc = String.fromEnvironment('BRIDGE');

/// Port of a real cloud server next to the emulator, and of the door that gives its code.
const _cloud = String.fromEnvironment('CLOUD');

/// Runs on a device or emulator, with the real Android code, database and files.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('create a project, import media, close, open again', (tester) async {
    var s = newAppState();
    await s.start();
    expect(s.error, null);
    final id = await s.createProject('Emulator test');

    // A file outside the app: saved in Downloads, then imported through its address like a chosen file.
    final screen = await _photo(s.cache);
    final original = await s.device.export(screen.path, 'photo.png', 'image/png');
    expect(await s.importUri(original['uri'] as String, 'photo', into: id), startsWith('Added: 1'));
    await s.openProject(id);
    final m = (s.project!['media'] as List).single as Json;
    expect((m['width'], m['height'], m['missing']), (2, 1, false));
    expect(File(m['path'] as String).lengthSync(), screen.lengthSync());

    // Sound, measured by the Android codecs.
    final tone = await _tone(s.cache);
    final sound = await s.device.export(tone.path, 'tone.wav', 'audio/x-wav');
    await s.importUri(sound['uri'] as String, 'audio', into: id);
    expect(((s.media['audio']!.first['info'] as Json)['seconds'] as num), closeTo(1, 0.1));

    // A damaged file is refused.
    final bad = await s.device.export(tone.path, 'broken.png', 'image/png');
    await expectLater(s.importUri(bad['uri'] as String, 'photo', into: id), throwsA(isA<AppException>()));

    final c = s.capabilities!;
    expect(c['ram_bytes'], greaterThan(5e8));
    expect(c['cores'], greaterThan(0));
    expect(await s.exportProject(id), contains('RestoreAI'));
    await s.store.close();

    s = newAppState();
    await s.start();
    await tester.pumpWidget(RestoreApp(s));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Emulator test'), findsWidgets);
    await tester.tap(find.text('Emulator test').first);
    await tester.pumpAndSettle();
    expect(find.text('photo.png'), findsOneWidget);
    expect(find.text('tone.wav'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widgetList<RawImage>(find.byType(RawImage)).any((i) => i.image != null), true, reason: 'photo shown');
    await s.deleteProject(id);
    expect(File(m['path'] as String).existsSync(), false);
    await s.store.close();
  });

  testWidgets('photos are restored with the real models', timeout: const Timeout(Duration(minutes: 15)), (
    tester,
  ) async {
    await tester.runAsync(() async {
      var s = newAppState();
      await s.start();
      final id = await s.createProject('Restoring');
      final photo = await _add(s, id, 'photo', 'portrait.jpg', 'image/jpeg', turnedPhoto);
      expect((photo['width'], photo['height']), (256, 320));

      // Enlarged, with the content in the same place and the right way up.
      var job = await _done(s, await s.restore(photo, 'photo_upscale', {'scale': 2}));
      debugPrint('upscale 2x: ${job['stats']}');
      final source = await _look(photo['path'] as String), large = await _look(job['output_path'] as String);
      expect((large.width, large.height), (512, 640));
      expect(_difference(source, large), lessThan(12));

      // Paused, taken over by a new start of the app, and continued.
      final big = await s.continueWith(job);
      final paused = await s.restore(big, 'photo_upscale', {'scale': 4});
      // Finished rows of tiles are kept; this photo has 4 rows of 4.
      await _until(s, paused, (j) => (j['progress'] as num) > 0.3);
      await s.pauseJob(_job(s, paused));
      await _until(s, paused, (j) => j['status'] == 'interrupted');
      await s.close();
      s = newAppState();
      await s.start();
      expect(_job(s, paused)['status'], 'interrupted');
      await s.resumeJob(_job(s, paused));
      await _until(s, paused, (j) => j['status'] == 'running' && (j['progress'] as num) > 0);
      expect(_job(s, paused)['progress'] as num, greaterThan(0.93 / 4));
      job = await _done(s, paused);
      final huge = await _look(job['output_path'] as String);
      expect((huge.width, huge.height), (2048, 2560));
      expect(_difference(large, huge), lessThan(12));

      // Cancelled: no result, and no working files stay.
      final cancelled = await s.restore(big, 'photo_upscale', {'scale': 4});
      await _until(s, cancelled, (j) => j['status'] == 'running');
      await s.cancelJob(_job(s, cancelled));
      await _until(s, cancelled, (j) => j['status'] == 'cancelled');
      expect(_job(s, cancelled)['output_path'], null);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(Directory('${s.files}/Jobs').listSync(), isEmpty);

      // The large models come from the internet, are checked, and then used.
      for (final type in ['photo_repair', 'photo_colorize']) {
        final model = s.modelFor(type);
        await s.downloadModel(model);
        for (var i = 0; i < 600 && model['ready'] != true && model['error'] == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        expect(model['error'], null);
        expect(model['ready'], true);
      }
      job = await _done(
        s,
        await s.restore(photo, 'photo_repair', {
          'strokes': [
            {
              'points': [40, 60, 200, 260],
              'width': 10,
              'erase': false,
            }, //
          ],
        }),
      );
      debugPrint('repair: ${job['stats']}');
      final repaired = await _look(job['output_path'] as String);
      expect((repaired.width, repaired.height), (256, 320));
      expect(_difference(source, repaired), lessThan(6));
      expect(_difference(source, repaired), greaterThan(0));
      job = await _done(
        s,
        await s.restore(photo, 'photo_colorize', {'strength': 1.0, 'saturation': 0.0, 'warmth': 0.0}),
      );
      debugPrint('color: ${job['stats']}');
      expect((await _look(job['output_path'] as String)).height, 320);

      await s.deleteProject(id);
      for (final type in ['photo_repair', 'photo_colorize']) {
        await s.deleteModel(s.modelFor(type));
      }
      expect(Directory('${s.files}/Results').listSync(), isEmpty);
      await s.close();
    });
  });

  testWidgets('sound is restored', timeout: const Timeout(Duration(minutes: 8)), (tester) async {
    await tester.runAsync(() async {
      final s = newAppState();
      await s.start();
      final id = await s.createProject('Sound');
      final noisy = await _add(s, id, 'audio', 'noisy.wav', 'audio/x-wav', _noisy(12));

      var job = await _done(
        s,
        await s.restore(noisy, 'audio_restore', {
          'sound': {...defaultSound, 'noise': 'gentle', 'hum': -1, 'normalize': false, 'strength': 1.0},
        }),
      );
      debugPrint('gentle: ${{...job['stats'] as Json}..removeWhere((k, _) => k.startsWith('peaks'))}');
      final before = _samples(noisy['path'] as String), after = _samples(job['output_path'] as String);
      // The first two seconds have noise only.
      final quiet = _loudness(after, 1, 2) - _loudness(before, 1, 2),
          tone = _loudness(after, 5, 6) - _loudness(before, 5, 6);
      debugPrint('noise $quiet dB, tone $tone dB');
      expect(quiet, lessThan(-8));
      expect(tone.abs(), lessThan(1.5));
      expect(after.length / 48000, closeTo(12, 0.05));

      // The AI model for speech, into a small file that Android can read again.
      job = await _done(
        s,
        await s.restore(noisy, 'audio_restore', {
          'sound': {...defaultSound, 'format': 'm4a'},
        }),
      );
      expect(job['output_path'], endsWith('.m4a'));
      expect((await s.device.mediaInfo(job['output_path'] as String, 'audio'))['seconds'] as num, closeTo(12, 0.2));

      job = await _done(s, await s.restore(noisy, 'audio_preview', {'sound': defaultSound, 'start': 3.0}));
      final stats = job['stats'] as Json;
      expect(File(stats['before'] as String).existsSync(), true);
      expect(stats['length'] as num, closeTo(9, 0.1));
      expect((stats['peaks'] as List).length, 600);

      // Only the sound of a video changes.
      final video = await _add(s, id, 'video', 'clip.mp4', 'video/mp4', smallVideo);
      job = await _done(s, await s.restore(video, 'audio_restore', {'sound': defaultSound, 'into_video': true}));
      final facts = await s.device.mediaInfo(job['output_path'] as String, 'video');
      expect((facts['width'], facts['height'], facts['codec'], facts['frames']), (128, 96, 'avc', 20));
      expect(facts['seconds'] as num, closeTo(2, 0.15));
      expect(facts['audio'], isNotNull);

      await s.deleteProject(id);
      await s.close();
    });
  });

  testWidgets('work is done on a paired PC', skip: _pc.isEmpty, timeout: const Timeout(Duration(minutes: 8)), (
    tester,
  ) async {
    await tester.runAsync(() async {
      var s = newAppState();
      await s.start();
      await _onPc('PUT', '/bridge', {'enabled': true});
      Future<String> link() async {
        final pairing = (await _onPc('POST', '/bridge/pairing'))['pairing'] as Json;
        return (pairing['link'] as String).replaceFirst(RegExp('a=[^&]*'), 'a=10.0.2.2');
      }

      // Another certificate is not accepted, even with the right code.
      final good = await link();
      final other = good.replaceFirst(RegExp('f=[^&]*'), 'f=${'0' * 64}');
      await expectLater(s.device.pairBegin(link: other), throwsA(isA<AppException>()));
      final found = await s.device.pairBegin(link: good);
      await s.pair();
      expect(s.pcs.single['name'], found['name']);
      await s.askPc(s.pcs.single['id'] as String);
      expect(s.pcAbout.values.single['error'], null);
      // The token is only stored encrypted, and nothing of it reaches the screen.
      expect(s.pcs.single.keys, isNot(contains('token')));

      final id = await s.createProject('On the PC');
      final photo = await _add(s, id, 'photo', 'portrait.jpg', 'image/jpeg', turnedPhoto);
      final here = s.pcs.single['id'] as String;

      // The router asks the phone and the PC. The emulator is measured with the real model.
      var plan = await s.plan(photo, 'photo_upscale', {'scale': 2});
      debugPrint(
        'router: ${[plan.best, ...plan.others].map((p) => '${p?.name} ${p?.score} ${p?.seconds} ${p?.measured} ${p?.blocked}')}',
      );
      final phone = [?plan.best, ...plan.others].firstWhere((p) => p.location == ProcessingLocation.localAndroid);
      expect((phone.measured, phone.seconds! > 0), ('history', true)); // from the photo test above
      final tile = s.modelFor('photo_upscale')['android'] as Json;
      expect(await s.device.speedTest('packages/restoreai_models/${tile['asset']}'), greaterThan(0));
      expect([?plan.best, ...plan.others].firstWhere((p) => p.pc == here).blocked, null);
      plan = await s.plan(photo, 'photo_face', {'strength': 0.8}); // the PC of this test has no model for faces
      expect(plan.best, null);
      var job = await _done(s, await s.restore(photo, 'photo_upscale', {'scale': 2}, pc: here));
      debugPrint('upscale on the PC: ${job['stats']}');
      final large = await _look(job['output_path'] as String);
      expect((large.width, large.height), (512, 640));
      expect(_difference(await _look(photo['path'] as String), large), lessThan(12));

      final noisy = await _add(s, id, 'audio', 'noisy.wav', 'audio/x-wav', _noisy(12));
      job = await _done(
        s,
        await s.restore(noisy, 'audio_restore', {
          'sound': {...defaultSound, 'noise': 'gentle', 'hum': -1, 'normalize': false, 'strength': 1.0},
        }, pc: here),
      );
      expect(((job['stats'] as Json)['peaks_after'] as List).length, 600);

      final video = await _add(s, id, 'video', 'clip.mp4', 'video/mp4', smallVideo);
      job = await _done(
        s,
        await s.restore(video, 'video_restore', {
          'settings': {'denoise': 1, 'fade': 0.5},
        }, pc: here),
      );
      final facts = await s.device.mediaInfo(job['output_path'] as String, 'video');
      expect((facts['width'], facts['height'], facts['codec'], facts['frames']), (128, 96, 'avc', 20));

      plan = await s.plan(photo, 'photo_upscale', {'scale': 2});
      final known = [?plan.best, ...plan.others].firstWhere((p) => p.pc == here);
      expect((known.measured, known.seconds! > 0), ('history', true)); // learned from the work above

      // Nothing stays on the PC, except the lines in the list.
      final left = await _onPc('GET', '/bridge');
      expect({for (final j in left['jobs'] as List) (j as Json)['status']}, {'delivered'});

      // The pairing survives a restart of the app, and ends at once when the PC removes the phone.
      await s.close();
      s = newAppState();
      await s.start();
      final pc = s.pcs.single;
      await s.askPc(pc['id'] as String);
      expect(s.pcAbout.values.single['error'], null);
      for (final d in (await _onPc('GET', '/bridge'))['devices'] as List) {
        await _onPc('DELETE', '/bridge/devices/${(d as Json)['id']}');
      }
      final refused = await s.restore(s.media['photo']!.first, 'photo_upscale', {'scale': 2}, pc: here);
      for (var i = 0; i < 300 && _job(s, refused)['status'] != 'failed'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(_job(s, refused)['error_code'], 'NOT_PAIRED');
      expect(await s.removePc(pc), null);
      expect(s.pcs, isEmpty);
      await s.deleteProject(id);
      await s.close();
    });
  });

  testWidgets('work is done on a cloud server', skip: _cloud.isEmpty, timeout: const Timeout(Duration(minutes: 5)), (
    tester,
  ) async {
    await tester.runAsync(() async {
      final s = newAppState();
      await s.start();
      expect(s.cloud, null);
      final [port, door] = _cloud.split(' ');
      final client = HttpClient();
      final answer = await (await client.getUrl(Uri.parse('http://10.0.2.2:$door/pair'))).close();
      final code = RegExp('Code: +([A-Z0-9]+)').firstMatch(await utf8.decodeStream(answer))![1]!;
      client.close();
      final found = await s.device.pairBegin(host: '10.0.2.2', port: int.parse(port));
      expect(found['cloud'], true);
      await s.pair(code: code);
      final id = s.cloud!['id'] as String;
      await s.askPc(id);
      expect((s.pcAbout[id]!['cloud'] as Json)['currency'], 'USD');

      final project = await s.createProject('In the cloud');
      final photo = await _add(s, project, 'photo', 'portrait.jpg', 'image/jpeg', turnedPhoto);
      final plan = await s.plan(photo, 'photo_upscale', {'scale': 2});
      expect(plan.best!.location, ProcessingLocation.localAndroid);
      expect(plan.others.single.blocked, null);
      // Android refuses it too when the user has not agreed.
      await expectLater(s.restore(photo, 'photo_upscale', {'scale': 2}, pc: id), throwsA(isA<AppException>()));
      await expectLater(
        s.device.startJob('job-x', {'type': 'pc_job', 'pc': id, 'kind': 'photo', 'work': 'photo_edit'}),
        throwsA(isA<AppException>().having((e) => e.code, 'code', 'CONSENT_MISSING')),
      );
      final job = await _done(s, await s.restore(photo, 'photo_upscale', {'scale': 2}, pc: id, agreed: true));
      debugPrint('upscale in the cloud: ${job['stats']}');
      expect((job['location'], (job['stats'] as Json)['cost'] != null), ('CLOUD', true));
      final large = await _look(job['output_path'] as String);
      expect((large.width, large.height), (512, 640));
      expect(await s.deleteCloudData(), contains('deleted'));
      expect(await s.removePc(s.cloud!), null);
      expect(s.cloud, null);
      await s.deleteProject(project);
      await s.close();
    });
  });
}

/// What the user does on the PC. The emulator reaches the computer it runs on at 10.0.2.2.
Future<Json> _onPc(String method, String path, [Json? body]) async {
  final [port, token] = _pc.split(' ');
  final client = HttpClient();
  final request = await client.openUrl(method, Uri.parse('http://10.0.2.2:$port$path'));
  request.headers.set('x-restoreai-token', token);
  if (body != null) {
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
  }
  final answer = await request.close();
  final text = await utf8.decodeStream(answer);
  client.close();
  expect(answer.statusCode, lessThan(300), reason: text);
  return jsonDecode(text) as Json;
}

/// Brings a file into the app the same way as a chosen file.
Future<Json> _add(AppState s, int project, String kind, String name, String mime, List<int> bytes) async {
  final f = await File('${s.cache}/$name').writeAsBytes(bytes);
  final saved = await s.device.export(f.path, name, mime);
  await s.importUri(saved['uri'] as String, kind, into: project);
  return s.media[kind]!.first;
}

Json _job(AppState s, int id) => s.jobs.firstWhere((j) => j['id'] == id);

Future<void> _until(AppState s, int id, bool Function(Json) ok) async {
  for (var i = 0; i < 3000 && !ok(_job(s, id)); i++) {
    if (_job(s, id)['status'] == 'failed') break;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect(ok(_job(s, id)), true, reason: '${_job(s, id)}');
}

Future<Json> _done(AppState s, int id) async {
  await _until(s, id, (j) => j['status'] == 'done');
  return _job(s, id);
}

Future<({int width, int height, Uint8List pixels})> _look(String path) async {
  final bytes = await File(path).readAsBytes();
  final full = (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;
  final small = (await (await ui.instantiateImageCodec(bytes, targetWidth: 64, targetHeight: 80)).getNextFrame()).image;
  return (width: full.width, height: full.height, pixels: (await small.toByteData())!.buffer.asUint8List());
}

/// The mean difference of the pictures when both are shown small.
double _difference(({int width, int height, Uint8List pixels}) a, ({int width, int height, Uint8List pixels}) b) {
  var sum = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    sum += (a.pixels[i] - b.pixels[i]).abs();
  }
  return sum / a.pixels.length;
}

/// White noise and 50 Hz hum everywhere, and a tone of 1 kHz after two seconds.
List<int> _noisy(int seconds) {
  const rate = 48000;
  final random = math.Random(1), data = ByteData(rate * seconds * 2);
  for (var i = 0; i < rate * seconds; i++) {
    final t = i / rate;
    final v =
        0.02 * (random.nextDouble() * 2 - 1) +
        0.02 * math.sin(2 * math.pi * 50 * t) +
        0.01 * math.sin(2 * math.pi * 150 * t) + //
        (t < 2 || t % 1 > 0.7 ? 0 : 0.3 * math.sin(2 * math.pi * 1000 * t));
    data.setInt16(i * 2, (v * 32767).round(), Endian.little);
  }
  return _wav(rate, data.buffer.asUint8List());
}

List<int> _wav(int rate, List<int> data) {
  List<int> u32(int v) => [v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255];
  return [
    ...'RIFF'.codeUnits, ...u32(36 + data.length), ...'WAVEfmt '.codeUnits, ...u32(16), 1, 0, 1, 0, //
    ...u32(rate), ...u32(rate * 2), 2, 0, 16, 0, ...'data'.codeUnits, ...u32(data.length), ...data,
  ];
}

/// The samples of a mono WAV file of this app, 16 or 24 bits.
List<double> _samples(String path) {
  final b = ByteData.sublistView(File(path).readAsBytesSync());
  final wide = b.getUint16(34, Endian.little) ~/ 8;
  var at = 12;
  while (b.getUint32(at) != 0x64617461) {
    at += 8 + b.getUint32(at + 4, Endian.little);
  }
  return [for (var i = at + 8; i + wide <= b.lengthInBytes; i += wide) b.getInt16(i + wide - 2, Endian.little) / 32768];
}

/// Level in dB between two times.
double _loudness(List<double> x, int from, int to) {
  final part = x.sublist(from * 48000, to * 48000);
  return 10 * math.log(part.fold(0.0, (s, v) => s + v * v) / part.length + 1e-12) / math.ln10;
}

Future<File> _photo(String folder) => File('$folder/photo.png').writeAsBytes(const [
  // 2 x 1 pixels
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  2,
  0,
  0,
  0,
  1,
  8,
  2,
  0,
  0,
  0,
  123,
  64,
  232,
  221,
  0,
  0,
  0,
  13,
  73,
  68,
  65,
  84,
  120,
  156,
  99,
  56,
  33,
  7,
  4,
  39,
  0,
  7,
  35,
  2,
  9,
  228,
  88,
  136,
  57,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
]);

Future<File> _tone(String folder) async {
  const rate = 8000;
  final data = List.generate(
    rate * 2,
    (i) => i.isEven
        ? 0
        : (i ~/ 20).isEven
        ? 20
        : 236,
  );
  return File('$folder/tone.wav').writeAsBytes(_wav(rate, data));
}
