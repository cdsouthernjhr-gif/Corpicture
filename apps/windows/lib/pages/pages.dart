import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';
import 'photo_page.dart';

String providerName(String? p) => switch (p) {
  'CPUExecutionProvider' => 'CPU',
  'DmlExecutionProvider' => 'Intel GPU (DirectML)',
  _ => 'not tested',
};

class DashboardPage extends StatelessWidget {
  const DashboardPage(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final hw = state.hardware;
    final checks = ((hw['report'] as Json?)?['checks'] as List? ?? []).cast<Json>();
    final open = state.jobs.where((j) => j['status'] == 'interrupted').toList();
    return PageFrame(
      title: 'Dashboard',
      actions: [
        FilledButton.tonalIcon(
          onPressed: () => state.go(videoPage),
          icon: const Icon(Icons.video_file_outlined),
          label: const Text('Restore a video'),
        ),
        const SizedBox(width: 10),
        FilledButton.icon(
          onPressed: () async {
            await pickPhoto(context, state);
            if (state.media != null) state.go(restorePage);
          },
          icon: const Icon(Icons.add_photo_alternate_outlined),
          label: const Text('Restore a photo'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Section(
            title: 'This PC',
            child: Column(
              children: [
                if (hw['scanning'] == true) const Fact('Hardware', 'Checking this PC. This can take a minute.'),
                if (hw['error'] != null) Fact('Hardware check failed', '${hw['error']}'),
                if (hw['report'] != null) ...[
                  Fact('AI runs on', providerName((hw['inference'] as Json)['selected'] as String?)),
                  Fact('Recommended profile', '${hw['recommended_profile']}'.toUpperCase()),
                  for (final c in checks.where((c) => c['status'] != 'PASS'))
                    Fact(c['name'] as String, '${c['detail']}'),
                ],
              ],
            ),
          ),
          if (open.isNotEmpty) ...[
            Text('Can be resumed', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
            for (final j in open) JobTile(job: j, state: state),
            const SizedBox(height: 10),
          ],
          Text('Recent jobs', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          if (state.jobs.isEmpty) const Text('No jobs yet.'),
          for (final j in state.jobs.where((j) => j['status'] != 'interrupted').take(5)) JobTile(job: j, state: state),
        ],
      ),
    );
  }
}

class QueuePage extends StatelessWidget {
  const QueuePage(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) => PageFrame(
    title: 'Processing Queue',
    scroll: false,
    child: state.jobs.isEmpty
        ? const Center(child: Text('No jobs yet. Choose a photo in one of the photo tools to start.'))
        : ListView(
            children: [for (final j in state.jobs) JobTile(job: j, state: state)],
          ),
  );
}

class ProjectsPage extends StatelessWidget {
  const ProjectsPage(this.state, {super.key});
  final AppState state;

  Future<String?> _askName(BuildContext context, String title, String initial) => showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(title: title, initial: initial),
  );

  Future<void> _delete(BuildContext context, Json p) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete "${p['name']}"?'),
        content: const Text('The project and its job list are removed. Your photos and results stay on disk.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete project')),
        ],
      ),
    );
    if (yes == true && context.mounted) await attempt(context, () => state.deleteProject(p['id'] as int));
  }

  @override
  Widget build(BuildContext context) => PageFrame(
    title: 'Project Library',
    actions: [
      FilledButton.icon(
        onPressed: () async {
          final name = await _askName(context, 'New project', '');
          if (name != null && context.mounted) await attempt(context, () => state.createProject(name));
        },
        icon: const Icon(Icons.add),
        label: const Text('New project'),
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (state.projects.isEmpty) const Text('No projects yet. Choosing a photo creates one for you.'),
        for (final p in state.projects)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Column(
              children: [
                ListTile(
                  title: Text('${p['name']}'),
                  subtitle: Text('Files: ${p['media_count']}  ·  Jobs: ${p['job_count']}'),
                  selected: p['id'] == state.projectId,
                  onTap: () => attempt(context, () => state.openProject(p['id'] as int)),
                  trailing: PopupMenuButton<String>(
                    tooltip: 'Project actions',
                    onSelected: (v) async {
                      final id = p['id'] as int;
                      switch (v) {
                        case 'rename':
                          final name = await _askName(context, 'Rename project', '${p['name']}');
                          if (name != null && context.mounted) {
                            await attempt(context, () => state.renameProject(p, name));
                          }
                        case 'duplicate':
                          await attempt(context, () => state.duplicateProject(id));
                        case 'export':
                          await attempt(context, () async {
                            final to = await getSaveLocation(suggestedName: 'restoreai-project-$id.json');
                            if (to == null) return null;
                            await state.exportProject(id, to.path);
                            return 'Saved ${to.path}';
                          });
                        case 'delete':
                          await _delete(context, p);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'rename', child: Text('Rename')),
                      PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
                      PopupMenuItem(value: 'export', child: Text('Export settings')),
                      PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
                ),
                if (p['id'] == state.projectId)
                  for (final m in ((state.project?['media'] as List?) ?? []).cast<Json>())
                    ListTile(
                      dense: true,
                      leading: Icon(m['kind'] == 'video' ? Icons.movie_outlined : Icons.photo_outlined),
                      title: Text(fileName(m['path'] as String)),
                      subtitle: Text('${m['width']} × ${m['height']}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final (label, page)
                              in m['kind'] == 'video'
                                  ? const [('Restore', videoPage), ('Scenes', videoPage + 1), ('Frames', framesPage)]
                                  : const [
                                      ('Restore', restorePage),
                                      ('Color', colorizePage),
                                      ('Faces', facePage),
                                      ('Upscale', upscalePage),
                                    ])
                            TextButton(
                              onPressed: () => attempt(context, () async {
                                final id = m['id'] as int;
                                m['kind'] == 'video' ? await state.selectVideo(id) : state.selectMedia(id);
                                state.go(page);
                                return null;
                              }),
                              child: Text(label),
                            ),
                        ],
                      ),
                    ),
              ],
            ),
          ),
      ],
    ),
  );
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial});
  final String title;
  final String initial;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    if (_name.text.trim().isNotEmpty) Navigator.pop(context, _name.text.trim());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _name,
      autofocus: true,
      decoration: const InputDecoration(labelText: 'Project name'),
      onSubmitted: (_) => _save(),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}

class ModelsPage extends StatelessWidget {
  const ModelsPage(this.state, {super.key});
  final AppState state;

  static const _status = {
    'tested_cpu': 'Tested on CPU',
    'cost_measured_only': 'Speed measured, quality not tested',
    'loads_in_ort': 'Loads, not tested on audio',
    'not_tested': 'Not tested',
  };

  @override
  Widget build(BuildContext context) => PageFrame(
    title: 'AI Model Manager',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Models are downloaded only when you ask for it. After that they work without internet.'),
        const SizedBox(height: 14),
        for (final m in state.models)
          Section(
            title: '${m['name']}',
            child: Column(
              children: [
                Fact('Installed', m['installed'] == true ? 'Yes' : 'No'),
                Fact('Testing', _status[m['status']] ?? '${m['status']}'),
                Fact('Size', '${((m['file_size_bytes'] as num) / 1e6).round()} MB'),
                Fact('License', '${m['license']}'),
                Fact('Notes', '${m['notes']}'),
                if (m['installed'] != true && m['can_install'] == true)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ModelInstall(model: m, state: state),
                    ),
                  ),
                if (m['installed'] == true && m['bundled_file'] == null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => attempt(context, () => state.removeModel(m['id'] as String)),
                      child: const Text('Remove from this PC'),
                    ),
                  ),
              ],
            ),
          ),
      ],
    ),
  );
}

class HardwarePage extends StatelessWidget {
  const HardwarePage(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final hw = state.hardware, st = state.stats, job = state.activeJob;
    final r = hw['report'] as Json?;
    final results = ((hw['inference'] as Json?)?['results'] as List? ?? []).cast<Json>();
    return PageFrame(
      title: 'Hardware Monitor',
      actions: [
        if (r != null)
          OutlinedButton(
            onPressed: () => attempt(context, () async {
              final text = const JsonEncoder.withIndent(' ').convert({'report': r, 'inference': hw['inference']});
              await Clipboard.setData(ClipboardData(text: text));
              return 'Hardware report copied';
            }),
            child: const Text('Copy report'),
          ),
        OutlinedButton(
          onPressed: hw['scanning'] == true || state.busy ? null : () => attempt(context, state.scanHardware),
          child: Text(hw['scanning'] == true ? 'Checking…' : 'Check again'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              Meter(label: 'CPU', value: '${st['cpu_percent']}%', percent: st['cpu_percent'] as num?),
              Meter(
                label: 'RAM',
                value: '${st['ram_used_gb']} of ${st['ram_total_gb']} GB',
                percent: st['ram_percent'] as num?,
              ),
              Meter(label: 'Disk', value: '${st['disk_free_gb']} GB free', percent: st['disk_percent'] as num?),
            ],
          ),
          const SizedBox(height: 14),
          Section(
            title: 'Now',
            child: Column(
              children: [
                Fact('Current job', job == null ? 'None' : fileName(job['source_path'] as String)),
                if (job != null) ...[
                  Fact('Runs on', providerName(job['provider'] as String?)),
                  Fact('Task', jobTitle(job)),
                  Fact('Progress', '${((job['progress'] as num) * 100).round()}%'),
                ],
                Fact('Temporary files', '${st['temp_used_gb']} GB in ${st['temp_dir']}'),
                const Fact('GPU usage', 'Not measured yet'),
              ],
            ),
          ),
          if (hw['error'] != null) Section(title: 'The last check failed', child: SelectableText('${hw['error']}')),
          if (r != null) ...[
            Section(
              title: 'AI speed test',
              child: Column(
                children: [
                  for (final x in results)
                    Fact(
                      providerName(x['provider'] as String?),
                      x['ok'] == true
                          ? '${((x['tiles'] as List).last as Json)['seconds']} s for one 256 × 256 tile'
                          : 'Cannot be used: ${x['error']}',
                    ),
                ],
              ),
            ),
            Section(
              title: 'Hardware',
              child: Column(
                children: [
                  Fact(
                    'System',
                    r['windows'] == null
                        ? '${r['system']}'
                        : '${r['windows']['edition']} ${r['windows']['release']} (build ${r['windows']['build']})',
                  ),
                  Fact('CPU', '${r['cpu']['model']}'),
                  Fact('Cores', '${r['cpu']['physical_cores']} cores, ${r['cpu']['logical_processors']} threads'),
                  for (final g in (r['gpus'] as List).cast<Json>())
                    Fact('GPU', '${g['name']}, driver ${g['driver_version']}'),
                  for (final v in (r['volumes'] as List).cast<Json>())
                    Fact('Drive ${v['drive']}', '${v['type']}, ${v['free_gb']} of ${v['total_gb']} GB free'),
                ],
              ),
            ),
            if ((r['checks'] as List).isNotEmpty)
              Section(
                title: 'Compatibility',
                child: Column(
                  children: [
                    for (final c in (r['checks'] as List).cast<Json>())
                      Row(
                        children: [
                          SizedBox(width: 60, child: StatusText(c['status'] as String)),
                          Expanded(child: Fact('${c['name']}', '${c['detail']}')),
                        ],
                      ),
                  ],
                ),
              ),
          ],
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
  AppState get s => widget.state;

  Future<void> _set(String key, Object value) => attempt(context, () => s.saveSettings({...s.settings, key: value}));

  Widget _choice(String label, String key, Map<String, String> options, String help) => _row(
    label,
    help,
    SegmentedButton<String>(
      segments: [for (final o in options.entries) ButtonSegment(value: o.key, label: Text(o.value))],
      selected: {s.settings[key] as String},
      onSelectionChanged: (v) => _set(key, v.first),
    ),
  );

  Widget _row(String label, String help, Widget control) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label),
              Text(help, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
        const SizedBox(width: 24),
        control,
      ],
    ),
  );

  Widget _slider(String label, String key, double min, double max, String help) => _row(
    label,
    help,
    _GbSlider(value: (s.settings[key] as num).toDouble(), min: min, max: max, onSaved: (v) => _set(key, v)),
  );

  Widget _folder(String label, String key, String standard) => _row(
    label,
    (s.settings[key] as String).isEmpty ? standard : s.settings[key] as String,
    Row(
      children: [
        if ((s.settings[key] as String).isNotEmpty)
          TextButton(onPressed: () => _set(key, ''), child: const Text('Use default')),
        OutlinedButton(
          onPressed: () async {
            final dir = await getDirectoryPath();
            if (dir != null && mounted) await _set(key, dir);
          },
          child: const Text('Change'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => PageFrame(
    title: 'Settings',
    child: Column(
      children: [
        Section(
          title: 'Processing',
          child: Column(
            children: [
              _choice('AI runs on', 'provider', const {
                'auto': 'Automatic',
                'cpu': 'CPU',
                'gpu': 'Intel GPU',
              }, 'Automatic uses the GPU only if it passed the speed test. If the GPU fails, the CPU takes over.'),
              _choice('Profile', 'profile', const {
                'auto': 'Automatic',
                'lite': 'Lite',
                'balanced': 'Balanced',
              }, 'Lite works in smaller pieces and uses less memory.'),
              _slider('Memory limit', 'ram_limit_gb', 1, 12, 'For AI work. 4 GB suits a PC with 16 GB.'),
            ],
          ),
        ),
        Section(
          title: 'Storage',
          child: Column(
            children: [
              _folder('Results folder', 'output_dir', 'Inside the app data folder'),
              _folder('Temporary folder', 'temp_dir', 'Inside the app data folder'),
              _slider('Temporary file limit', 'temp_limit_gb', 1, 100, 'Jobs that need more space do not start.'),
              _row(
                'Temporary files',
                '${s.stats['temp_used_gb']} GB in use. Files of unfinished jobs are kept.',
                OutlinedButton(onPressed: () => attempt(context, s.cleanTemp), child: const Text('Clean')),
              ),
            ],
          ),
        ),
        const Section(
          title: 'Privacy',
          child: Text('Everything runs on this PC. The app does not send your photos anywhere.'),
        ),
      ],
    ),
  );
}

class _GbSlider extends StatefulWidget {
  const _GbSlider({required this.value, required this.min, required this.max, required this.onSaved});
  final double value, min, max;
  final ValueChanged<double> onSaved;
  @override
  State<_GbSlider> createState() => _GbSliderState();
}

class _GbSliderState extends State<_GbSlider> {
  double? moving;
  @override
  Widget build(BuildContext context) {
    final v = (moving ?? widget.value).clamp(widget.min, widget.max);
    return Row(
      children: [
        SizedBox(
          width: 260,
          child: Slider(
            value: v,
            min: widget.min,
            max: widget.max,
            onChanged: (x) => setState(() => moving = x.roundToDouble()),
            onChangeEnd: (x) {
              setState(() => moving = null);
              widget.onSaved(x.roundToDouble());
            },
          ),
        ),
        SizedBox(width: 60, child: Text('${v.round()} GB')),
      ],
    );
  }
}
