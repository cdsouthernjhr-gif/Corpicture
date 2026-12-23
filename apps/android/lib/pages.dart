import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';

import 'app_state.dart';
import 'pcs.dart';
import 'restore.dart';

const _icons = {'photo': Icons.photo_outlined, 'video': Icons.movie_outlined, 'audio': Icons.graphic_eq_outlined};
const _titles = {'photo': 'Photos', 'video': 'Videos', 'audio': 'Audio'};
const _none = {'photo': 'No photos yet.', 'video': 'No videos yet.', 'audio': 'No audio yet.'};

String mediaFacts(Json m) {
  final info = m['info'] as Json? ?? const {};
  return [
    if (m['width'] != null) '${m['width']} × ${m['height']}',
    if (info['seconds'] != null) shortTime(info['seconds'] as num),
    fileSize(m['size_bytes'] as num),
  ].join('  ·  ');
}

class HomePage extends StatelessWidget {
  const HomePage(this.state, this.go, {super.key});
  final AppState state;
  final ValueChanged<int> go;

  @override
  Widget build(BuildContext context) {
    final c = state.capabilities;
    final open = state.jobs.where((j) => const ['queued', 'running', 'interrupted'].contains(j['status'])).toList();
    return PageFrame(
      title: 'Home',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, kind) in mediaTypes.keys.indexed)
                FilledButton.tonalIcon(
                  onPressed: state.importing
                      ? null
                      : () => attempt(context, () async {
                          final done = await state.import(kind);
                          if (done != null) go(i + 1);
                          return done;
                        }),
                  icon: Icon(_icons[kind]),
                  label: Text('Add ${kind == 'audio' ? 'audio' : '${kind}s'}'),
                ),
            ],
          ),
          const SizedBox(height: 18),
          if (open.isNotEmpty) ...[
            Text('Work in progress', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
            for (final j in open) JobTile(state, j, key: ValueKey(j['id']), named: true),
            const SizedBox(height: 10),
          ],
          const Section(
            title: 'On this device',
            child: Text(
              'Enlarge, clean, repair and color photos, and clean the sound of recordings and videos, '
              'without internet. Restoring the pictures of a video and faces needs your Windows PC, see Devices.',
            ),
          ),
          if (state.projects.isNotEmpty) ...[
            Text('Recent projects', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
            for (final p in state.projects.take(4)) ProjectTile(state, p),
            const SizedBox(height: 10),
          ],
          if (c != null)
            Section(
              title: 'This device',
              child: Column(
                children: [
                  Fact('Free storage', fileSize(c['disk_free_bytes'] as num)),
                  Fact('Memory', fileSize(c['ram_bytes'] as num)),
                  Fact('Windows PC', state.pcs.isEmpty ? 'Not paired' : state.pcs.map((pc) => pc['name']).join(', ')),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class MediaPage extends StatelessWidget {
  const MediaPage(this.state, this.kind, {super.key});
  final AppState state;
  final String kind;

  @override
  Widget build(BuildContext context) {
    final list = state.media[kind]!;
    return PageFrame(
      title: _titles[kind]!,
      scroll: false,
      actions: [
        FilledButton.icon(
          onPressed: state.importing ? null : () => attempt(context, () => state.import(kind)),
          icon: const Icon(Icons.add),
          label: const Text('Add'),
        ),
      ],
      child: list.isEmpty
          ? Center(child: Text(_none[kind]!))
          : GridView.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 220,
                mainAxisExtent: 210,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: list.length,
              itemBuilder: (context, i) => _MediaCard(state, list[i]),
            ),
    );
  }
}

class _MediaCard extends StatelessWidget {
  const _MediaCard(this.state, this.media);
  final AppState state;
  final Json media;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => openMedia(context, state, media),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: MediaPicture(state, media, longest: 480)),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(fileName(media['path'] as String), maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  media['missing'] == true ? 'Not on this device' : mediaFacts(media),
                  style: media['missing'] == true ? const TextStyle(color: warningColor) : mutedText(context),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// The photo, a picture of the video, or a sign for sound.
class MediaPicture extends StatefulWidget {
  const MediaPicture(this.state, this.media, {super.key, this.longest = 1800});
  final AppState state;
  final Json media;
  final int longest;
  @override
  State<MediaPicture> createState() => _MediaPictureState();
}

class _MediaPictureState extends State<MediaPicture> {
  late final Future<String> thumbnail = widget.state.thumbnail(widget.media);

  @override
  Widget build(BuildContext context) {
    final m = widget.media, sign = Center(child: Icon(_icons[m['kind']], size: 40));
    if (m['missing'] == true || m['kind'] == 'audio') return sign;
    if (m['kind'] == 'photo') return PhotoView(m['path'] as String, longest: widget.longest);
    return FutureBuilder(
      future: thumbnail,
      builder: (_, r) => r.hasData ? PhotoView(r.data!, longest: widget.longest) : sign,
    );
  }
}

Future<void> openMedia(BuildContext context, AppState state, Json media) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MediaDetails(state, media)));

class MediaDetails extends StatefulWidget {
  const MediaDetails(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<MediaDetails> createState() => _MediaDetailsState();
}

class _MediaDetailsState extends State<MediaDetails> {
  int? shown; // the chosen result; null: the last one
  bool original = false;

  AppState get state => widget.state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: state, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final media = widget.media;
    final info = media['info'] as Json? ?? const {}, missing = media['missing'] == true;
    final photo = media['kind'] == 'photo';
    final project = state.projects.where((p) => p['id'] == media['project_id']).firstOrNull;
    final jobs = photo ? state.jobs.where((j) => j['media_id'] == media['id']).toList() : const <Json>[];
    final done = jobs.where((j) => j['status'] == 'done' && File('${j['output_path']}').existsSync());
    final result = original ? null : done.where((j) => j['id'] == shown).firstOrNull ?? done.firstOrNull;
    return Scaffold(
      appBar: AppBar(title: Text(fileName(media['path'] as String))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (media['kind'] != 'audio') ...[
              SizedBox(
                height: MediaQuery.sizeOf(context).height * (photo ? 0.45 : 0.3),
                child: result == null
                    ? InteractiveViewer(maxScale: 8, child: SizedBox.expand(child: MediaPicture(state, media)))
                    : CompareView(
                        key: ValueKey(result['id']),
                        before: media['path'] as String,
                        after: result['output_path'] as String,
                      ),
              ),
              const SizedBox(height: 16),
            ],
            if (result != null)
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => setState(() => original = true),
                    child: const Text('Show the original only'),
                  ),
                  TextButton(
                    onPressed: () => attempt(context, () async {
                      final next = await state.continueWith(result);
                      if (context.mounted) {
                        await Navigator.pushReplacement(
                          context,
                          MaterialPageRoute<void>(builder: (_) => MediaDetails(state, next)),
                        );
                      }
                      return null;
                    }),
                    child: const Text('Restore the result further'),
                  ),
                ],
              ),
            if (missing)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'This file is not on this device. The project comes from another device.',
                  style: TextStyle(color: warningColor),
                ),
              )
            else if (photo)
              PhotoActions(state, media)
            else ...[
              if (media['kind'] == 'video' && state.pcs.isNotEmpty)
                VideoWork(state, media)
              else if (info['audio'] != null)
                SoundPanel(state, media)
              else
                const Text('This video has no sound. Restoring its pictures needs a Windows PC, see Devices.'),
            ],
            const SizedBox(height: 12),
            for (final j in jobs)
              JobTile(
                state,
                j,
                key: ValueKey(j['id']),
                onShow: () => setState(() {
                  shown = j['id'] as int;
                  original = false;
                }),
              ),
            const SizedBox(height: 8),
            if (project != null) Fact('Project', '${project['name']}'),
            if (media['width'] != null) Fact('Resolution', '${media['width']} × ${media['height']}'),
            if (info['seconds'] != null) Fact('Length', shortTime(info['seconds'] as num)),
            if (info['frame_rate'] != null) Fact('Frame rate', '${info['frame_rate']} fps'),
            if (info['codec'] != null) Fact('Video format', '${info['codec']}'),
            if (!photo) Fact('Sound', '${info['audio'] ?? 'none'}'),
            Fact('Size', fileSize(media['size_bytes'] as num)),
            const SizedBox(height: 16),
            if (!missing)
              OutlinedButton(
                onPressed: () => attempt(context, () => state.exportMedia(media)),
                child: const Text('Save a copy of the original in Downloads'),
              ),
            TextButton(
              onPressed: () async {
                final yes = await confirm(
                  context,
                  title: 'Take this file out of the project?',
                  text: 'The copy inside RestoreAI and its results are deleted. Your original file is not touched.',
                  action: 'Take out',
                );
                if (!yes || !context.mounted) return;
                await attempt(context, () => state.removeMedia(media['id'] as int));
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('Take out of the project'),
            ),
          ],
        ),
      ),
    );
  }
}

class ProjectTile extends StatelessWidget {
  const ProjectTile(this.state, this.project, {super.key});
  final AppState state;
  final Json project;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 8),
    child: ListTile(
      title: Text('${project['name']}'),
      subtitle: Text('Files: ${project['media_count']}  ·  Changed ${'${project['updated_at']}'.split('T').first}'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => attempt(context, () async {
        await state.openProject(project['id'] as int);
        if (context.mounted) {
          await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ProjectDetails(state)));
        }
        return null;
      }),
    ),
  );
}

enum _Order { newest, oldest, name }

class ProjectsPage extends StatefulWidget {
  const ProjectsPage(this.state, {super.key});
  final AppState state;
  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  String search = '';
  _Order order = _Order.newest;
  AppState get state => widget.state;

  Future<void> _import() => attempt(context, () async {
    final text = await state.pickProjectFile();
    if (text == null) return null;
    try {
      await state.importProject(text);
    } on AppException catch (e) {
      if (e.code != 'PROJECT_CONFLICT' || !mounted) rethrow;
      final copy = await confirm(
        context,
        title: 'Import a copy?',
        text: '${e.message} The existing project is not changed. The file can be added as a second project.',
        action: 'Import a copy',
      );
      if (!copy) return null;
      await state.importProject(text, asCopy: true);
    }
    return 'Project imported';
  });

  @override
  Widget build(BuildContext context) {
    final shown = state.projects.where((p) => '${p['name']}'.toLowerCase().contains(search.toLowerCase())).toList();
    if (order == _Order.name) {
      shown.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    } else if (order == _Order.oldest) {
      shown.sort((a, b) => '${a['updated_at']}'.compareTo('${b['updated_at']}'));
    }
    return PageFrame(
      title: 'Projects',
      actions: [
        IconButton(tooltip: 'Import a project file', onPressed: _import, icon: const Icon(Icons.file_open_outlined)),
        FilledButton.icon(
          onPressed: () async {
            final name = await askName(context, title: 'New project');
            if (name != null && context.mounted) await attempt(context, () => state.createProject(name));
          },
          icon: const Icon(Icons.add),
          label: const Text('New'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search projects'),
            onChanged: (v) => setState(() => search = v),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: DropdownButton<_Order>(
              value: order,
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: _Order.newest, child: Text('Newest first')),
                DropdownMenuItem(value: _Order.oldest, child: Text('Oldest first')),
                DropdownMenuItem(value: _Order.name, child: Text('By name')),
              ],
              onChanged: (v) => setState(() => order = v!),
            ),
          ),
          if (state.projects.isEmpty)
            const Text('No projects yet. Adding a photo creates one for you.')
          else if (shown.isEmpty)
            const Text('No project has this name.'),
          for (final p in shown) ProjectTile(state, p),
        ],
      ),
    );
  }
}

class ProjectDetails extends StatelessWidget {
  const ProjectDetails(this.state, {super.key});
  final AppState state;

  Future<void> _action(BuildContext context, String action, Json p) async {
    final id = p['id'] as int;
    switch (action) {
      case 'rename':
        final name = await askName(context, title: 'Rename project', initial: '${p['name']}');
        if (name != null && context.mounted) await attempt(context, () => state.renameProject(id, name));
      case 'duplicate':
        await attempt(context, () async {
          await state.duplicateProject(id);
          return 'Project duplicated';
        });
      case 'export':
        await attempt(context, () => state.exportProject(id));
      case 'delete':
        final yes = await confirm(
          context,
          title: 'Delete "${p['name']}"?',
          text: 'The project, its results and the copies inside RestoreAI are deleted. Your original files are not touched.',
          action: 'Delete project',
        );
        if (!yes || !context.mounted) return;
        await attempt(context, () => state.deleteProject(id));
        if (context.mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) {
      final p = state.project;
      if (p == null) return const Scaffold();
      final media = (p['media'] as List).cast<Json>();
      return Scaffold(
        appBar: AppBar(
          title: Text('${p['name']}'),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'Project actions',
              onSelected: (v) => _action(context, v, p),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'rename', child: Text('Rename')),
                PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
                PopupMenuItem(value: 'export', child: Text('Export project file')),
                PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (state.importing) const LinearProgressIndicator(),
              Wrap(
                spacing: 8,
                children: [
                  for (final kind in mediaTypes.keys)
                    OutlinedButton.icon(
                      onPressed: state.importing
                          ? null
                          : () => attempt(context, () => state.import(kind, into: p['id'] as int)),
                      icon: Icon(_icons[kind]),
                      label: Text(kind == 'audio' ? 'Audio' : _titles[kind]!),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (media.isEmpty) const Text('This project has no files yet.'),
              for (final m in media)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: SizedBox(
                    width: 56,
                    height: 56,
                    child: MediaPicture(state, m, longest: 160, key: ValueKey(m['id'])),
                  ),
                  title: Text(fileName(m['path'] as String), maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: m['missing'] == true
                      ? const Text('Not on this device', style: TextStyle(color: warningColor))
                      : Text(mediaFacts(m)),
                  onTap: () => openMedia(context, state, m),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class DevicesPage extends StatelessWidget {
  const DevicesPage(this.state, {super.key});
  final AppState state;

  static const _heat = {
    0: 'Normal',
    1: 'Slightly warm',
    2: 'Warm',
    3: 'Hot, the device slows down',
    4: 'Very hot',
    5: 'Too hot',
    6: 'Shutting down',
  };

  @override
  Widget build(BuildContext context) {
    final c = state.capabilities;
    return PageFrame(
      title: 'Devices',
      actions: [
        IconButton(
          tooltip: 'Check again',
          onPressed: () => attempt(context, state.measure),
          icon: const Icon(Icons.refresh),
        ),
      ],
      child: Column(
        children: [
          Section(
            title: 'This device',
            child: c == null
                ? const Text('Checking this device…')
                : Column(
                    children: [
                      Fact('Model', '${c['model']}'),
                      Fact('Android', '${c['android']} (API ${c['api']})'),
                      Fact('Chip', '${c['chip'] ?? 'Not reported by this device'}'),
                      Fact('Processor', '${c['cores']} cores, ${c['abi']}'),
                      Fact(
                        'Memory',
                        '${fileSize(c['ram_bytes'] as num)}, ${fileSize(c['ram_free_bytes'] as num)} free'
                            '${c['low_ram_device'] == true ? '. Android calls this a low-memory device.' : ''}',
                      ),
                      Fact(
                        'Storage',
                        '${fileSize(c['disk_free_bytes'] as num)} free of ${fileSize(c['disk_bytes'] as num)}',
                      ),
                      Fact(
                        'Battery',
                        c['battery_percent'] == null
                            ? 'Not reported'
                            : '${c['battery_percent']}%${c['charging'] == true ? ', charging' : ''}'
                                  '${c['power_saver'] == true ? ', power saver is on' : ''}',
                      ),
                      Fact('Temperature', _heat[c['thermal_status']] ?? 'Not reported'),
                    ],
                  ),
          ),
          PcSection(state),
          CloudSection(state),
        ],
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage(this.state, {super.key});
  final AppState state;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late Future<Map<String, int>> use = widget.state.storage();

  @override
  Widget build(BuildContext context) => PageFrame(
    title: 'Settings',
    child: Column(
      children: [
        Section(
          title: 'AI models',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [for (final m in widget.state.models) ModelTile(widget.state, m)],
          ),
        ),
        Section(
          title: 'Storage',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FutureBuilder(
                future: use,
                builder: (_, r) => Column(
                  children: [for (final e in (r.data ?? const <String, int>{}).entries) Fact(e.key, fileSize(e.value))],
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: () => attempt(context, () async {
                  final done = await widget.state.cleanUp();
                  if (mounted) setState(() => use = widget.state.storage());
                  return done;
                }),
                child: const Text('Clean temporary files'),
              ),
            ],
          ),
        ),
        Section(
          title: 'Where work is done',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              WherePicker(widget.state),
              Text(
                'Work on this phone goes on when you leave the app, and pauses when the battery is low or the storage is '
                'full. A file goes to the cloud only after you agreed to it, each time.',
                style: mutedText(context),
              ),
            ],
          ),
        ),
        const Section(
          title: 'Privacy',
          child: Text(
            'Your files stay on this device. The app has no account, and Android does not back up its files to the '
            'cloud. The internet is used only to download an AI model when you ask for it. Files go to a Windows PC only '
            'when you paired it and chose it for the work, or agreed to the recommendation. A cloud server gets a file only '
            'when you connected it yourself and agreed for that file.',
          ),
        ),
        Section(
          title: 'About',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('RestoreAI Studio for Android 0.6.0'),
              TextButton(
                onPressed: () => showLicensePage(context: context),
                child: const Text('Licenses'),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
