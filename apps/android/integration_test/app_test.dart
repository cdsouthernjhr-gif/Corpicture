import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:restoreai_android/main.dart';
import 'package:shared_core/shared_core.dart';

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
  List<int> u32(int v) => [v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255];
  return File('$folder/tone.wav').writeAsBytes([
    ...'RIFF'.codeUnits, ...u32(36 + data.length), ...'WAVEfmt '.codeUnits, ...u32(16), 1, 0, 1, 0, //
    ...u32(rate), ...u32(rate * 2), 2, 0, 16, 0, ...'data'.codeUnits, ...u32(data.length), ...data,
  ]);
}
