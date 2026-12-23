import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'backend.dart';
import 'pages/pages.dart';
import 'pages/photo_page.dart';
import 'pages/video_pages.dart';

void main() {
  final state = AppState();
  runApp(RestoreAiApp(state));
  unawaited(_start(state));
}

Future<void> _start(AppState state) async {
  try {
    final backend = await BackendProcess.start();
    unawaited(
      backend.process.exitCode.then(
        (code) => state.fail('The backend stopped (code $code).\n${backend.errors.join('\n')}'),
      ),
    );
    await state.connect(backend.api);
  } catch (e) {
    state.fail('$e');
  }
}

class RestoreAiApp extends StatelessWidget {
  const RestoreAiApp(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF3E8BFF),
      brightness: Brightness.dark,
      surface: const Color(0xFF14171D),
      surfaceContainerLow: const Color(0xFF1D2129),
    );
    return MaterialApp(
      title: 'RestoreAI Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: scheme.surface,
        cardTheme: const CardThemeData(elevation: 0, margin: EdgeInsets.zero),
      ),
      home: ListenableBuilder(listenable: state, builder: (_, _) => Shell(state)),
    );
  }
}

/// Every page of the finished app. Pages that are not built yet name their phase.
const _pages = <(IconData, String, int?)>[
  (Icons.space_dashboard_outlined, 'Dashboard', null),
  (Icons.auto_fix_high_outlined, 'Photo Restoration', null),
  (Icons.palette_outlined, 'Photo Colorization', null),
  (Icons.face_outlined, 'Face Restoration', null),
  (Icons.photo_size_select_large_outlined, 'Photo Upscaling', null),
  (Icons.movie_outlined, 'Video Restoration', null),
  (Icons.view_timeline_outlined, 'Scene Editor', null),
  (Icons.burst_mode_outlined, 'Frame Editor', null),
  (Icons.graphic_eq_outlined, 'Audio Restoration', 4),
  (Icons.memory_outlined, 'AI Model Manager', null),
  (Icons.queue_outlined, 'Processing Queue', null),
  (Icons.folder_outlined, 'Project Library', null),
  (Icons.monitor_heart_outlined, 'Hardware Monitor', null),
  (Icons.settings_outlined, 'Settings', null),
];

class Shell extends StatelessWidget {
  const Shell(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    if (state.fatal != null || !state.ready) {
      return Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: state.fatal == null
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [CircularProgressIndicator(), SizedBox(height: 20), Text('Starting RestoreAI Studio…')],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('RestoreAI Studio cannot continue', style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 14),
                      SelectableText(state.fatal!),
                      const SizedBox(height: 14),
                      const Text('Close the app and open it again. Unfinished jobs can then be resumed.'),
                    ],
                  ),
          ),
        ),
      );
    }
    final running = state.jobs.where((j) => j['status'] == 'running' || j['status'] == 'queued').length;
    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            child: SizedBox(
              width: 268,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
                      child: Text('RestoreAI Studio', style: Theme.of(context).textTheme.titleLarge),
                    ),
                    for (final (i, (icon, label, phase)) in _pages.indexed)
                      ListTile(
                        dense: true,
                        horizontalTitleGap: 10,
                        visualDensity: VisualDensity.compact,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        leading: Icon(icon, size: 20),
                        title: Text(label),
                        trailing: phase != null
                            ? Text('Phase $phase')
                            : label == 'Processing Queue' && running > 0
                            ? Badge(label: Text('$running'))
                            : null,
                        enabled: phase == null,
                        selected: state.page == i,
                        selectedTileColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.16),
                        onTap: () => state.go(i),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: switch (_pages[state.page].$2) {
              'Photo Restoration' => PhotoPage(state, PhotoTool.restore, key: ValueKey(('restore', state.mediaId))),
              'Photo Colorization' => PhotoPage(state, PhotoTool.colorize, key: ValueKey(('color', state.mediaId))),
              'Face Restoration' => PhotoPage(state, PhotoTool.faces, key: ValueKey(('faces', state.mediaId))),
              'Video Restoration' => VideoPage(state, VideoTool.restore, key: ValueKey(('video', state.videoId))),
              'Scene Editor' => VideoPage(state, VideoTool.scenes, key: ValueKey(('scenes', state.videoId))),
              'Frame Editor' => VideoPage(state, VideoTool.frames, key: ValueKey(('frames', state.videoId))),
              'Photo Upscaling' => PhotoPage(state, PhotoTool.upscale, key: ValueKey(('upscale', state.mediaId))),
              'AI Model Manager' => ModelsPage(state),
              'Processing Queue' => QueuePage(state),
              'Project Library' => ProjectsPage(state),
              'Hardware Monitor' => HardwarePage(state),
              'Settings' => SettingsPage(state),
              _ => DashboardPage(state),
            },
          ),
        ],
      ),
    );
  }
}
