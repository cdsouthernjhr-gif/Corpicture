import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:restoreai_studio/app_state.dart';
import 'package:restoreai_studio/backend.dart';
import 'package:restoreai_studio/main.dart';

Json job(int id, String status, {double progress = 0}) => {
  'id': id,
  'media_id': 1,
  'project_id': 1,
  'status': status,
  'progress': progress,
  'params': {'scale': 4},
  'source_path': r'C:\Photos\grandma.jpg',
  'output_path': null,
  'provider': 'CPUExecutionProvider',
  'stats': null,
  'error': null,
  'note': null,
};

class FakeApi implements Api {
  final stream = StreamController<Json>();
  final calls = <String>[];
  Json settings = {
    'provider': 'auto',
    'profile': 'auto',
    'threads': 0,
    'ram_limit_gb': 4,
    'temp_limit_gb': 10,
    'temp_dir': '',
    'output_dir': '',
  };

  @override
  Future<dynamic> send(String method, String path, [Object? body]) async {
    calls.add('$method $path');
    if (method == 'PUT' && path == '/settings') return settings = body! as Json;
    if (path == '/jobs/2/cancel') throw ApiException('This job has already ended.');
    return switch (path) {
      '/jobs' => <Json>[job(1, 'interrupted')],
      '/projects' => <Json>[],
      '/models' => <Json>[],
      '/hardware' => <String, dynamic>{'scanning': false, 'error': null, 'report': null, 'inference': null},
      '/settings' => settings,
      '/stats' => <String, dynamic>{
        'cpu_percent': 5,
        'ram_percent': 40,
        'ram_used_gb': 6.4,
        'ram_total_gb': 16,
        'disk_free_gb': 200,
        'disk_percent': 60,
        'temp_used_gb': 0,
        'temp_dir': 'temp',
      },
      _ => null,
    };
  }

  @override
  Stream<Json> events() => stream.stream;
  @override
  void close() {}
}

Future<(FakeApi, AppState)> open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1360, 820);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = FakeApi(), state = AppState();
  await tester.pumpWidget(RestoreAiApp(state));
  expect(find.textContaining('Starting'), findsOneWidget);
  await state.connect(api);
  await tester.pump();
  addTearDown(state.dispose);
  return (api, state);
}

void main() {
  testWidgets('every finished page opens and unfinished ones do not', (tester) async {
    final (_, state) = await open(tester);
    for (final page in [
      'Photo Upscaling',
      'AI Model Manager',
      'Processing Queue',
      'Project Library',
      'Hardware Monitor',
      'Settings',
    ]) {
      await tester.ensureVisible(find.widgetWithText(ListTile, page));
      await tester.tap(find.widgetWithText(ListTile, page));
      await tester.pump();
      expect(find.text(page), findsNWidgets(2), reason: page);
      expect(tester.takeException(), isNull);
    }
    final before = state.page;
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Video Restoration'));
    await tester.tap(find.widgetWithText(ListTile, 'Video Restoration'), warnIfMissed: false);
    expect(state.page, before);
  });

  testWidgets('interrupted job can be resumed, and progress and errors are shown', (tester) async {
    final (api, _) = await open(tester);
    await tester.tap(find.text('Resume'));
    await tester.pump();
    expect(api.calls, contains('POST /jobs/1/resume'));
    api.stream.add({'type': 'job', 'job': job(2, 'running')});
    api.stream.add({'type': 'progress', 'id': 2, 'progress': 0.5, 'eta': 30});
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('50%'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('This job has already ended.'), findsOneWidget);
  });

  testWidgets('settings are saved', (tester) async {
    final (api, _) = await open(tester);
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Settings'));
    await tester.tap(find.widgetWithText(ListTile, 'Settings'));
    await tester.pump();
    await tester.tap(find.text('Lite'));
    await tester.pump();
    expect(api.settings['profile'], 'lite');
    expect(api.settings['ram_limit_gb'], 4);
  });

  testWidgets('a lost backend is reported', (tester) async {
    final (api, _) = await open(tester);
    unawaited(api.stream.close());
    await tester.pump();
    await tester.pump();
    expect(find.text('RestoreAI Studio cannot continue'), findsOneWidget);
  });
}
