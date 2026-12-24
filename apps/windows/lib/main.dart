import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_ui/shared_ui.dart';

import 'app_state.dart';
import 'backend.dart';
import 'pages/audio_page.dart';
import 'pages/bridge_page.dart';
import 'pages/cloud_page.dart';
import 'pages/editor_page.dart';
import 'pages/film_page.dart';
import 'pages/pages.dart';
import 'pages/projects_page.dart';
import 'pages/settings_page.dart';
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
    return MaterialApp(
      title: 'RestoreAI Studio',
      debugShowCheckedModeBanner: false,
      theme: restoreAiTheme(),
      home: ListenableBuilder(listenable: state, builder: (_, _) => Shell(state)),
    );
  }
}

/// The menu. Sections that are not built yet name their phase and cannot be opened.
const _menu = <(IconData, String, Area?, int?)>[
  (Icons.space_dashboard_outlined, 'Dashboard', Area.dashboard, null),
  (Icons.auto_fix_high_outlined, 'Photo Restoration', Area.photo, null),
  (Icons.movie_outlined, 'Video Restoration', Area.video, null),
  (Icons.graphic_eq_outlined, 'Audio Restoration', Area.audio, null),
  (Icons.folder_outlined, 'Projects', Area.projects, null),
  (Icons.memory_outlined, 'AI Models', Area.models, null),
  (Icons.phonelink_outlined, 'Device Bridge', Area.bridge, null),
  (Icons.cloud_outlined, 'Cloud', Area.cloud, null),
  (Icons.queue_outlined, 'Jobs', Area.queue, null),
  (Icons.monitor_heart_outlined, 'Hardware', Area.hardware, null),
  (Icons.settings_outlined, 'Settings', Area.settings, null),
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
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 20),
                      Text('Starting RestoreAI Studio…'),
                      SizedBox(height: 8),
                      Text('The first start can take a few minutes on an older PC.'),
                    ],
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
                    for (final (icon, label, section, phase) in _menu)
                      ListTile(
                        dense: true,
                        horizontalTitleGap: 10,
                        visualDensity: VisualDensity.compact,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        leading: Icon(icon, size: 20),
                        title: Text(label),
                        trailing: phase != null
                            ? Text('Phase $phase')
                            : section == Area.queue && running > 0
                            ? Badge(label: Text('$running'))
                            : null,
                        enabled: phase == null,
                        selected: state.page.section == section,
                        selectedTileColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.16),
                        onTap: () => state.openSection(section!),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: Column(
              children: [
                if (state.notice != null)
                  MaterialBanner(
                    content: Text(state.notice!),
                    actions: [TextButton(onPressed: state.closeNotice, child: const Text('Close'))],
                  ),
                Expanded(child: _page(context)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _page(BuildContext context) {
    Widget photo(PhotoTool tool) => PhotoPage(state, tool, key: ValueKey((tool, state.mediaId)));
    Widget video(VideoTool tool) => VideoPage(state, tool, key: ValueKey((tool, state.videoId)));
    final page = switch (state.page) {
      Place.dashboard => DashboardPage(state),
      Place.restore => photo(PhotoTool.restore),
      Place.colorize => photo(PhotoTool.colorize),
      Place.faces => photo(PhotoTool.faces),
      Place.film => FilmPage(state, key: ValueKey(('film', state.mediaId))),
      Place.upscale => photo(PhotoTool.upscale),
      Place.edit => PhotoEditorPage(state, key: ValueKey(('edit', state.mediaId))),
      Place.video => video(VideoTool.restore),
      Place.scenes => video(VideoTool.scenes),
      Place.frames => video(VideoTool.frames),
      Place.audio => AudioPage(state, key: ValueKey(('audio', state.soundId))),
      Place.projects => ProjectsPage(state),
      Place.models => ModelsPage(state),
      Place.bridge => BridgePage(state),
      Place.cloud => CloudPage(state),
      Place.queue => QueuePage(state),
      Place.hardware => HardwarePage(state),
      Place.settings => SettingsPage(state),
    };
    final tabs = Place.values.where((p) => p.section == state.page.section).toList();
    if (tabs.length == 1) return page;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 10, 22, 0),
          child: Row(
            children: [
              for (final t in tabs)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: TextButton(
                    key: ValueKey(t),
                    style: TextButton.styleFrom(
                      backgroundColor: t == state.page
                          ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.16)
                          : null,
                    ),
                    onPressed: () => state.go(t),
                    child: Text(t.label),
                  ),
                ),
            ],
          ),
        ),
        Expanded(child: page),
      ],
    );
  }
}
