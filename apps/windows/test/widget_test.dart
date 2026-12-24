import 'package:restoreai_studio/widgets.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:restoreai_studio/app_state.dart';
import 'package:restoreai_studio/backend.dart';
import 'package:restoreai_studio/pages/bridge_page.dart';
import 'package:restoreai_studio/pages/editor_page.dart';
import 'package:restoreai_studio/main.dart';

Json job(int id, String status, {double progress = 0}) => {
  'id': id,
  'type': 'photo_upscale',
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

class FakeSound implements Sound {
  static final all = <FakeSound>[];
  FakeSound() {
    all.add(this);
  }
  final moves = StreamController<Duration>.broadcast(), end = StreamController<void>.broadcast();
  String? path;
  double volume = 1;
  Duration at = Duration.zero;
  bool playing = false, closed = false;
  @override
  Future<void> open(String path) async => this.path = path;
  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> seek(Duration to) async => at = to;
  @override
  Future<void> setVolume(double volume) async => this.volume = volume;
  @override
  Stream<Duration> get position => moves.stream;
  @override
  Stream<void> get ended => end.stream;
  @override
  Future<void> dispose() async => closed = true;
}

/// One gray pixel.
const _pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNoAAAAggCBd81ytgAAAABJRU5ErkJggg==';

class FakeApi implements Api {
  final stream = StreamController<Json>();
  final calls = <String>[];
  bool lama = true, jobsDone = false;
  Object? lastBody;
  Json settings = {
    'provider': 'auto',
    'profile': 'auto',
    'threads': 0,
    'ram_limit_gb': 4,
    'temp_limit_gb': 10,
    'temp_dir': '',
    'output_dir': '',
  };

  Json bridge = {
    'enabled': false,
    'running': false,
    'keep_files': false,
    'name': 'STUDIO-PC',
    'port': null,
    'error': null,
    'pairing': null, //
    'addresses': ['192.168.1.20'],
    'devices': <Json>[
      {'id': 'aa', 'name': 'Telefon Ibu', 'paired_at': '2026-12-01T10:00:00+00:00', 'last_seen_at': null},
    ],
    'jobs': <Json>[
      {
        'id': 4, 'device_name': 'Telefon Ibu', 'name': 'wedding.mp4', 'type': 'video_restore', 'size_bytes': 2000000, //
        'received_bytes': 500000, 'status': 'uploading', 'progress': null, 'error': null, 'finished_at': null,
      },
    ],
  };

  Json cloud = {
    'providers': [
      {'id': 'restoreai_server', 'title': 'Your own RestoreAI server', 'about': 'A computer you rent.'},
    ],
    'connection': null, 'where': 'auto', 'account': null, 'error': null, //
    'this_pc': <String, dynamic>{'jobs': 0, 'seconds': 0, 'cost': null},
  };
  static const _account = <String, dynamic>{
    'used_seconds': 600, 'left_seconds': 3000, 'minutes_per_month': 60, 'jobs': 2, 'price_per_hour': 0.5, //
    'currency': 'USD', 'keep_hours': 24, 'functions': <String, dynamic>{},
  };
  Json here = {'problem': null, 'seconds': 900, 'basis': 'history', 'waiting': 0, 'cpu_percent': 4, 'ram_bytes': 1e9};

  Object _cloud(String method, String path, Json? body) {
    if (path == '/cloud/connection' && method == 'POST') {
      cloud = {
        ...cloud,
        'connection': <String, dynamic>{
          'title': 'Your own RestoreAI server', 'name': 'My server', 'host': '203.0.113.7', 'since': '2026-12-23', //
        },
        'account': _account,
      };
    } else if (path == '/cloud/connection') {
      cloud = {...cloud, 'connection': null};
      return <String, dynamic>{...cloud, 'told': true};
    } else if (path == '/cloud/where') {
      cloud = {...cloud, ...body!};
    } else if (path == '/cloud/plan') {
      return <String, dynamic>{
        'work': <String, dynamic>{
          'kind': 'photo', 'size': 5000, 'ending': '.png', 'width': 800, 'height': 600, 'channels': 2, //
        },
        'here': here,
        'cloud': <String, dynamic>{
          'problem': null, 'seconds': 60, 'basis': 'history', 'cost': 0.02, 'currency': 'USD', 'waiting': 0, //
        },
        'account': _account,
      };
    }
    return cloud;
  }

  Json _bridge(String method, String path, Json? body) {
    if (path == '/bridge' && body != null) {
      bridge = {...bridge, ...body, 'running': body['enabled'] ?? bridge['running'], 'port': 47653};
    } else if (path == '/bridge/pairing') {
      final on = method == 'POST';
      final code = {
        'code': 'ABCD2345',
        'seconds_left': 300,
        'link': 'x',
        'qr': ['101', '010', '111'],
      };
      bridge = {...bridge, 'pairing': on ? code : null};
    } else if (method == 'DELETE') {
      bridge = {...bridge, 'devices': <Json>[]};
    }
    return bridge;
  }

  @override
  Future<dynamic> send(String method, String path, [Object? body]) async {
    calls.add('$method $path');
    lastBody = body ?? lastBody;
    if (method == 'PUT' && path == '/settings') return settings = body! as Json;
    if (path == '/jobs/2/cancel') throw ApiException('This job has already ended.');
    return switch (path) {
      '/jobs' => <Json>[job(1, 'interrupted')],
      _ when path.startsWith('/cloud') => _cloud(method, path, body as Json?),
      _ when path.startsWith('/bridge') => _bridge(method, path, body as Json?),
      '/projects' when method == 'POST' => <String, dynamic>{'id': 1},
      '/projects' => <Json>[
        {'id': 1, 'name': 'Family', 'media_count': 1, 'job_count': 0},
      ],
      '/projects/1' => <String, dynamic>{
        'id': 1,
        'name': 'Family',
        'media': [
          {'id': 1, 'kind': 'photo', 'path': 'missing.png', 'width': 800, 'height': 600, 'size_bytes': 5000},
          {'id': 9, 'kind': 'video', 'path': 'film.mp4', 'width': 640, 'height': 480, 'size_bytes': 5000},
        ],
      },
      '/media/1/color/versions' => <Json>[
        {'version': 1, 'jpeg': _pixel},
        {'version': 3, 'jpeg': _pixel},
      ],
      '/media/1/film/preview' ||
      '/media/1/film/preview?marks=true' => {'jpeg': _pixel, 'lost': 'blue', 'ai_ready': jobsDone},
      '/media/1/tint/suggest' => <String, dynamic>{'light': 15.0, 'color': '#5a4030'},
      '/media/1/edit/preview' ||
      '/media/1/color/preview' ||
      '/media/1/tint/preview' => <String, dynamic>{'jpeg': _pixel},
      '/projects/1/media' => <String, dynamic>{'id': 12, 'kind': 'audio'},
      '/media/12/sound' => <String, dynamic>{
        'path': 'tape.ogg',
        'info': <String, dynamic>{'audio': 'vorbis', 'seconds': 100.0, 'sample_rate': 44100, 'channels': 2},
        'peaks': [0.1, 0.5, 0.2],
        'lufs': -30.2,
        'hum': 50,
      },
      _ when path.startsWith('/jobs/') && path.endsWith('/listen') => <String, dynamic>{
        'path': '${path.split('/')[2]}.wav',
      },
      '/media/12/listen' => <String, dynamic>{'path': 'listen.m4a'},
      _ when path.contains('/waveform') => <String, dynamic>{
        'info': <String, dynamic>{'seconds': path.startsWith('/jobs/30/') ? 15.0 : 100.0},
        'peaks': [0.1, 0.3],
      },
      '/media/9/estimate' => <String, dynamic>{'temp_gb': 0.1, 'result_gb': 0.1, 'disk_free_gb': 200, 'ram_gb': 0.6},
      '/media/9/video' => <String, dynamic>{
        'path': 'film.mp4',
        'info': <String, dynamic>{'width': 640, 'height': 480, 'fps': '25', 'frames': 100},
        'scenes': <Json>[
          {'id': 5, 'start': 0, 'end': 40, 'excluded': false, 'settings': null},
          {'id': 6, 'start': 40, 'end': 100, 'excluded': true, 'settings': null},
        ],
        'fixed': <int>[],
      },
      '/media/9/frames' => <String, dynamic>{
        'fixed': [3, 4],
      },
      _ when path.startsWith('/media/9/frames/') => <String, dynamic>{'path': 'missing.png', 'fixed': null},
      _ when path.startsWith('/media/9/thumbs') || path.startsWith('/media/9/scenes') => <Json>[],
      '/media/1/faces' => <Json>[
        {
          'box': [100.0, 100.0, 200.0, 200.0],
          'small': false,
        },
        {
          'box': [600.0, 100.0, 30.0, 30.0],
          'small': true,
        },
      ],
      '/models' || '/models/lama-opencv/install' => <Json>[
        {
          'id': 'lama-opencv',
          'name': 'LaMa',
          'installed': lama,
          'progress': null,
          'install_error': null,
          'can_install': true,
          'file_size_bytes': 92591623,
          'license': 'Apache-2.0',
          'status': 'tested_cpu',
          'notes': '',
          'download_url': 'https://huggingface.co/x',
          'bundled_file': null,
        },
      ],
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
  testWidgets('every page opens', (tester) async {
    final (_, state) = await open(tester);
    await state.openProject(1);
    for (final (entry, titles) in [
      (
        'Photo Restoration',
        [
          'Photo Restoration',
          'Photo Colorization',
          'Face Restoration',
          'Film Negative',
          'Photo Upscaling',
          'Photo Editor',
        ],
      ),
      ('Video Restoration', ['Video Restoration', 'Scene Editor', 'Frame Editor']),
      ('Projects', ['Projects']),
      ('AI Models', ['AI Models']),
      ('Device Bridge', ['Device Bridge']),
      ('Cloud', ['Cloud']),
      ('Jobs', ['Jobs']),
      ('Hardware', ['Hardware']),
      ('Settings', ['Settings']),
      ('Dashboard', ['Dashboard']),
    ]) {
      await tester.tap(find.widgetWithText(ListTile, entry));
      await tester.pump();
      final places = Place.values.where((p) => p.section == state.page.section).toList();
      expect(places.length, titles.length, reason: entry);
      for (final (i, title) in titles.indexed) {
        if (titles.length > 1) await tester.tap(find.byKey(ValueKey(places[i])));
        await tester.pump(const Duration(seconds: 1));
        expect(
          find.descendant(of: find.byType(PageFrame), matching: find.text(title)),
          findsWidgets,
          reason: title,
        );
        expect(tester.takeException(), isNull);
      }
    }
    // Every section opens the tab that was used last.
    await tester.tap(find.widgetWithText(ListTile, 'Photo Restoration'));
    expect(state.page, Place.edit);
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
    await tester.tap(find.text('Cancel').first);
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

  testWidgets('damage is painted in photo pixels and sent to the backend', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.restore);
    await tester.pump();
    final button = find.widgetWithText(FilledButton, 'Repair marked areas');
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    final centre = tester.getCenter(find.byType(MaskPainter));
    await tester.dragFrom(centre, const Offset(60, 0));
    await tester.pump();
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    final body = api.lastBody! as Json;
    expect(body['type'], 'photo_repair');
    final points = (((body['params'] as Json)['strokes'] as List).single as Json)['points'] as List;
    expect(points[0], closeTo(400, 2)); // the centre of an 800 x 600 photo
    expect(points[1], closeTo(300, 2));
    expect(points[points.length - 2], greaterThan(420));
  });

  testWidgets('a model is only downloaded after the user agrees', (tester) async {
    final (api, state) = await open(tester);
    api.lama = false;
    await state.refresh();
    await state.openProject(1);
    state.go(Place.restore);
    await tester.pump();
    await tester.tap(find.text('Download 93 MB'));
    await tester.pumpAndSettle();
    expect(find.textContaining('huggingface.co'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(api.calls, isNot(contains('POST /models/lama-opencv/install')));
    await tester.tap(find.text('Download 93 MB'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download 93 MB').last);
    await tester.pumpAndSettle();
    expect(api.calls, contains('POST /models/lama-opencv/install'));
  });

  testWidgets('only clear faces are selected at first, and clicking changes that', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.faces);
    await tester.pumpAndSettle();
    expect(find.textContaining('Faces selected: 1 of 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('face-1')));
    await tester.pump();
    expect(find.textContaining('another person'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('face-0')));
    await tester.pump();
    await tester.tap(find.text('Restore faces'));
    await tester.pump();
    final body = api.lastBody! as Json;
    expect(body['type'], 'photo_face');
    expect((body['params'] as Json)['faces'], [1]);
  });

  testWidgets('a chosen color is painted and sent', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.colorize);
    await tester.pump();
    await tester.tap(find.text('By hand'));
    await tester.pump();
    await tester.tap(find.text('Clothes'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('#3058b0')));
    await tester.pump();
    await tester.dragFrom(tester.getCenter(find.byType(MaskPainter)), const Offset(50, 0));
    await tester.pump(const Duration(milliseconds: 200));
    final button = find.text('Save this version');
    await tester.scrollUntilVisible(button, 80, scrollable: find.byType(Scrollable).last);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
    final body = api.lastBody! as Json;
    expect(body['type'], 'photo_tint');
    expect((((body['params'] as Json)['strokes'] as List).single as Json)['color'], '#3058b0');
  });

  testWidgets('the photo follows the sliders and the painted colors', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.jobs = [
      {
        ...job(5, 'done'),
        'type': 'photo_colorize',
        'output_path': 'colored.png',
        'params': {'strength': 1.1, 'saturation': 0.4, 'warmth': 0.1},
      },
    ];
    state.go(Place.colorize);
    await tester.pump();
    expect(find.text('Intensity: 110%'), findsOneWidget); // as the result was made
    await tester.tap(find.text('Soft'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(api.calls, contains('POST /media/1/color/preview'));
    expect((api.lastBody! as Json)['strength'], 0.55);
    await tester.tap(find.byKey(const ValueKey('version-3')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect((api.lastBody! as Json)['version'], 3);
    await tester.scrollUntilVisible(
      find.text('This is a preview. Save it to keep it.'),
      80,
      scrollable: find.byType(Scrollable).last,
    );
    expect(tester.widget<CompareView>(find.byType(CompareView)).preview, isNotNull);

    await tester.scrollUntilVisible(find.text('By hand'), -80, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('By hand'));
    await tester.pump();
    await tester.dragFrom(tester.getCenter(find.byType(MaskPainter)), const Offset(50, 0));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(tester.widget<MaskPainter>(find.byType(MaskPainter)).previewed, 1);
    expect(find.text('Black hair'), findsOneWidget); // a dark place
    expect(find.text('Blond hair'), findsNothing);
    await tester.tap(find.text("AI's estimate"));
    await tester.pump(const Duration(milliseconds: 200));
    expect(state.marksFor(1).colorStrokes.single.color, '#5a4030');
  });

  testWidgets('a film is restored with marks of known colors', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.film);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.textContaining('the blue layer'), findsOneWidget);
    expect(find.text('Restore colors with AI'), findsOneWidget);
    await tester.tap(find.text('White'));
    await tester.pump();
    await tester.tapAt(tester.getCenter(find.byKey(const ValueKey('film-marks'))));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    final point = ((api.lastBody! as Json)['points'] as List).single as Json;
    expect(point['kind'], 'white');
    expect(point['x'], closeTo(0.5, 0.01));
    expect(point['size'], 0.3);
    final reach = tester.getSize(find.byKey(const ValueKey('film-reach'))).width;
    await tester.tapAt(tester.getTopLeft(find.byKey(const ValueKey('film-size'))) + const Offset(40, 24));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    final smaller = ((api.lastBody! as Json)['points'] as List).single as Json;
    expect(smaller['size'], lessThan(0.15));
    expect(tester.getSize(find.byKey(const ValueKey('film-reach'))).width, lessThan(reach));
    await tester.tap(find.byKey(const ValueKey('film-point-0')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect((api.lastBody! as Json)['points'], isEmpty);
    api.jobsDone = true;
    await tester.tap(find.text('Restore colors with AI'));
    await tester.pump();
    expect((api.lastBody! as Json)['type'], 'photo_film');
    state.jobs = [
      {...job(8, 'done'), 'type': 'photo_film', 'output_path': 'film.png'},
    ];
    state.marksChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.text('Save this version'), findsOneWidget); // the colors of the AI are in the preview now
  });

  testWidgets('the before and after line follows the mouse', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: CompareView(before: 'a.png', after: 'b.png'),
      ),
    );
    double line() => tester.getTopLeft(find.byKey(const ValueKey('compare-line'))).dx;
    final start = line();
    final width = tester.getSize(find.byType(CompareView)).width;
    await tester.dragFrom(Offset(width / 2, 200), Offset(-width / 4, 0));
    await tester.pump();
    expect(line(), closeTo(start - width / 4, 3));
    await tester.tapAt(Offset(width * 0.9, 200));
    await tester.pump();
    expect(line(), closeTo(width * 0.9, 3));
  });

  testWidgets('video settings are sent, and long jobs can be paused', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    expect(state.mediaId, 1); // the photo and the video are open side by side
    state.go(Place.video);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Scenes to restore: 1 of 2'), findsOneWidget);
    await tester.ensureVisible(find.text('Strong'));
    await tester.pump();
    await tester.tap(find.text('Strong'));
    await tester.pump();
    final button = find.text('Restore video');
    await tester.scrollUntilVisible(button, 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(button);
    await tester.pump();
    final body = api.lastBody! as Json;
    expect(api.calls, contains('POST /media/9/restore'));
    expect((body['settings'] as Json)['denoise'], 2);
    api.stream.add({
      'type': 'job',
      'job': {...job(7, 'running'), 'type': 'video_restore', 'media_id': 9},
    });
    await tester.pump();
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Pause'), 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.text('Pause'));
    await tester.pump();
    await tester.tap(find.text('Pause'));
    await tester.pump();
    expect(api.calls, contains('POST /jobs/7/pause'));
  });

  testWidgets('scenes are chosen on the timeline', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.scenes);
    await tester.pump(const Duration(seconds: 1));
    final line = tester.getRect(find.byKey(const ValueKey('timeline')));
    await tester.tapAt(Offset(line.left + line.width * 0.8, line.center.dy));
    await tester.pump();
    expect(find.text('Scene 2'), findsOneWidget);
    await tester.tap(find.text('Restore').last);
    await tester.pump();
    expect(api.lastBody, {
      'ids': [6],
      'excluded': false,
    });
  });

  testWidgets('a range of frames is rebuilt', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.frames);
    state.showFrame(3);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.textContaining('First:'));
    await tester.pump();
    await tester.tap(find.byTooltip('Next frame'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.textContaining('Last:'));
    await tester.pump();
    await tester.tap(find.text('Rebuild 2 frames'));
    await tester.pump(const Duration(seconds: 1));
    expect(api.lastBody, {'start': 3, 'end': 5});
    await tester.pump(const Duration(seconds: 1));
    expect(state.video!.fixed, [3, 4]);
    // The large picture is loaded again.
    expect(api.calls.lastIndexOf('GET /media/9/frames/4'), greaterThan(api.calls.indexOf('PUT /media/9/frames')));
  });

  testWidgets('photo edits can be undone, redone and saved', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.edit);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byTooltip('Turn right'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Result: 600 × 800'), findsOneWidget);
    expect((api.lastBody! as Json)['rotate'], 90);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Result: 800 × 600'), findsOneWidget);
    await tester.tap(find.byTooltip('Redo'));
    await tester.pump();
    await tester.tap(find.text('Crop'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('1:1'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Result: 600 × 600'), findsOneWidget);
    // Turning keeps the same part of the photo.
    await tester.tap(find.byTooltip('Turn left'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Save as a new photo'));
    await tester.pump();
    final params = (api.lastBody! as Json)['params'] as Json;
    expect(params['rotate'], 0);
    expect(params['crop'], [100.0, 0.0, 600.0, 600.0]);
  });

  testWidgets('a corner of the crop frame can be dragged', (tester) async {
    Rect? got;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 400,
            height: 300,
            child: CropArea(
              size: const Size(800, 600),
              crop: const Rect.fromLTWH(0, 0, 800, 600),
              ratio: null,
              onChanged: (r, finished) => got = finished ? got : r,
              child: const SizedBox(),
            ),
          ),
        ),
      ),
    );
    final box = tester.getRect(find.byType(CropArea));
    final drag = await tester.startGesture(box.bottomRight - const Offset(2, 2));
    await drag.moveBy(const Offset(-50, -50));
    await drag.moveBy(const Offset(-50, -50));
    await drag.up();
    expect(got!.topLeft, Offset.zero);
    expect(got!.width, closeTo(596, 6));
    expect(got!.height, closeTo(396, 6));
  });

  testWidgets('the size of an upscaled photo is chosen', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.upscale);
    await tester.pump();
    await tester.tap(find.text('Full HD'));
    await tester.pump();
    expect(find.text('Result: 1440 × 1080'), findsOneWidget);
    await tester.tap(find.text('Custom'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'Width'), '9000');
    await tester.pump();
    expect(find.textContaining('more than 4x'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Width'), '1000');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Upscale'));
    await tester.pump();
    expect((api.lastBody! as Json)['params'], {'width': 1000, 'height': null, 'keep_aspect': true});
  });

  testWidgets('projects can be searched', (tester) async {
    final (_, state) = await open(tester);
    state.go(Place.projects);
    await tester.pump();
    final name = state.projects.first['name'] as String;
    expect(find.text(name), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pump();
    expect(find.text('No project has this name.'), findsOneWidget);
  });

  testWidgets('a video preset sets everything at once', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    state.go(Place.video);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('HD Upscale'));
    await tester.pump(const Duration(seconds: 1));
    expect(state.video!.options['height'], 1080);
    expect((state.video!.options['settings'] as Json)['deblock'], true);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'HD Upscale')).selected, true);
    expect(api.calls, contains('POST /media/9/estimate'));
  });

  testWidgets('sound: settings are sent, and original and result are compared at the same place', (tester) async {
    final (api, state) = await open(tester);
    FakeSound.all.clear();
    state.newSound = FakeSound.new;
    await tester.runAsync(() => state.addSound('tape.ogg'));
    state.go(Place.audio);
    await tester.pump();
    await tester.pump();
    expect(find.text('Hum of 50 Hz was found.'), findsOneWidget);
    expect(state.sound!.options['hum'], 50, reason: 'hum that was found is removed unless the user says no');
    expect(FakeSound.all.single.path, 'listen.m4a');

    await tester.tap(find.text('Music'));
    await tester.pump();
    await tester.tapAt(tester.getCenter(find.byKey(const ValueKey('wave-0'))));
    await tester.pump();
    await tester.tap(find.text('Preview 15 seconds from here'));
    await tester.pump();
    final sent = api.lastBody! as Json;
    expect(sent['start'], closeTo(50, 0.5));
    expect((sent['sound'] as Json)['noise'], 'gentle');

    Json sound(int id, String type, Json stats) => {
      ...job(id, 'done'),
      'type': type,
      'media_id': 12,
      'output_path': '$id.wav',
      'stats': {'seconds': 2, 'peak_ram_mb': 200, ...stats},
    };
    api.stream.add({
      'type': 'job',
      'job': sound(30, 'audio_preview', {'before': 'before.wav', 'start': 50.0}),
    });
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final [_, before, after] = FakeSound.all;
    expect((before.path, after.path), ('before.wav', '30.wav'));
    expect(find.text('0:50 / 1:05'), findsOneWidget);
    await tester.tap(find.byTooltip('Play'));
    await tester.pump();
    expect([before.playing, after.playing, before.volume, after.volume], [true, true, 0, 1]);
    after.moves.add(const Duration(seconds: 6));
    await tester.pump();
    await tester.pump();
    expect(find.text('0:56 / 1:05'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(SoundCompare), matching: find.text('Original')).last);
    await tester.pump();
    expect([before.playing, after.playing, before.volume, after.volume], [true, true, 1, 0]);

    // A finished recording is shown as soon as it is newer than the preview.
    await tester.tap(find.text('Restore recording'));
    await tester.pump();
    expect(api.calls, contains('POST /media/12/sound/restore'));
    api.stream.add({'type': 'job', 'job': sound(31, 'audio_restore', {})});
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(FakeSound.all.last.path, '31.wav');
    expect(before.closed && after.closed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Device Bridge is switched on, shows a code, and removes a phone', (tester) async {
    final (api, state) = await open(tester);
    state.go(Place.bridge);
    await tester.pump();
    await tester.pump();
    final pair = find.ancestor(of: find.text('Pair a phone'), matching: find.bySubtype<FilledButton>());
    expect(tester.widget<FilledButton>(pair).onPressed, isNull);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(api.lastBody, {'enabled': true});
    expect(find.textContaining('192.168.1.20'), findsOneWidget);
    expect(find.textContaining('Receiving 25%'), findsOneWidget);
    await tester.ensureVisible(pair);
    await tester.tap(pair);
    await tester.pump();
    expect(find.text('ABCD 2345'), findsOneWidget);
    expect(find.byType(QrCode), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.ensureVisible(find.text('Remove'));
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('DELETE /bridge/devices/aa'));
    expect(find.text('No phone is paired yet.'), findsNothing); // the code is still shown
    expect(tester.takeException(), isNull);
    api.stream.add({'type': 'bridge'});
    await tester.pump(const Duration(seconds: 1));
    expect(api.calls.last, 'GET /bridge');
    state.go(Place.dashboard);
    await tester.pump();
  });

  testWidgets('a photo goes to the cloud only after the user agreed', (tester) async {
    final (api, state) = await open(tester);
    await state.openProject(1);
    Future<void> clean() async {
      state.go(Place.upscale);
      await tester.pumpAndSettle();
      final start = find.widgetWithText(FilledButton, 'Upscale');
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pumpAndSettle();
    }

    // Without a connection nothing is asked and nothing changes.
    await clean();
    expect(api.calls.where((c) => c.contains('/cloud/')), isEmpty);
    expect(api.calls, contains('POST /jobs'));

    state.go(Place.cloud);
    await tester.pumpAndSettle();
    expect(find.text('Not connected'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '203.0.113.7');
    await tester.enterText(find.byType(TextField).last, 'ABCD2345');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect((api.lastBody! as Json)['form'], {'address': '203.0.113.7', 'code': 'ABCD2345'});
    expect(find.text('60 minutes a month'), findsOneWidget);

    // This PC is recommended although the cloud is faster.
    api.calls.clear();
    await clean();
    expect(find.text('Recommended: This PC'), findsOneWidget);
    expect(find.textContaining('It could be faster'), findsOneWidget);
    expect(find.textContaining('only place'), findsNothing);
    await tester.ensureVisible(find.text('Process in the cloud'));
    await tester.tap(find.text('Process in the cloud'));
    await tester.pumpAndSettle();
    expect(find.text('Send this file to the cloud?'), findsOneWidget);
    expect(find.text('About 0.02 USD'), findsOneWidget);
    expect(find.textContaining('after 24 hours at the latest'), findsOneWidget);
    await tester.tap(find.text('Do not send'));
    await tester.pumpAndSettle();
    expect(api.calls, isNot(contains('POST /cloud/jobs')));
    expect(api.calls, isNot(contains('POST /jobs')));

    // A PC that cannot do it: the cloud is recommended, and still asks. So does the fixed choice.
    api.here = {...api.here, 'problem': 'This needs more memory.'};
    await clean();
    expect(find.text('Recommended: My server'), findsOneWidget);
    await tester.tap(find.text('Use recommended'));
    await tester.pumpAndSettle();
    expect(find.text('Send this file to the cloud?'), findsOneWidget);
    await tester.tap(find.text('Do not send'));
    await tester.pumpAndSettle();
    await state.setCloudWhere('cloud');
    await clean();
    await tester.tap(find.text('Send and process'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('POST /cloud/jobs'));
    final sent = api.lastBody! as Json;
    expect((sent['consent'], sent['type'], sent['media_id']), (true, 'photo_upscale', 1));

    state.go(Place.cloud);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
    await tester.pumpAndSettle();
    expect(find.text('Not connected'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
