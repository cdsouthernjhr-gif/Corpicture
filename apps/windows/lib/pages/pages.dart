import 'dart:convert';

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
    final hw = state.hardware, st = state.stats;
    final checks = ((hw['report'] as Json?)?['checks'] as List? ?? []).cast<Json>();
    List<Json> having(List<String> status) => state.jobs.where((j) => status.contains(j['status'])).toList();
    final open = having(['interrupted']), active = having(['running', 'queued']);
    final recent = having(['done', 'failed', 'cancelled']);
    final title = Theme.of(context).textTheme.titleMedium;
    final installed = state.models.where((m) => m['installed'] == true).length;
    Widget start(IconData icon, String label, VoidCallback? action, [String? note]) => SizedBox(
      width: 250,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: action,
          child: Opacity(
            opacity: action == null ? 0.5 : 1,
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  Icon(icon),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label),
                        if (note != null) Text(note, style: mutedText(context)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return PageFrame(
      title: 'Dashboard',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              start(Icons.add_photo_alternate_outlined, 'Restore a photo', () async {
                await pickPhoto(context, state);
                if (state.media != null) state.go(Place.restore);
              }),
              start(Icons.video_file_outlined, 'Restore a video', () => state.go(Place.video)),
              start(Icons.graphic_eq_outlined, 'Restore audio', null, 'Not built yet'),
            ],
          ),
          const SizedBox(height: 18),
          for (final (label, jobs) in [('Active jobs', active), ('Can be resumed', open)])
            if (jobs.isNotEmpty) ...[
              Text(label, style: title),
              const SizedBox(height: 10),
              for (final j in jobs) JobTile(job: j, state: state),
              const SizedBox(height: 10),
            ],
          if (state.projects.isNotEmpty) ...[
            Text('Recent projects', style: title),
            const SizedBox(height: 10),
            for (final p in state.projects.take(4))
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text('${p['name']}'),
                  subtitle: Text('Files: ${p['media_count']}  ·  Jobs: ${p['job_count']}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => attempt(context, () async {
                    await state.openProject(p['id'] as int);
                    state.go(Place.projects);
                    return null;
                  }),
                ),
              ),
            const SizedBox(height: 10),
          ],
          Section(
            title: 'This PC',
            child: Column(
              children: [
                const Fact('Work is done', 'On this PC'),
                if (hw['scanning'] == true) const Fact('Hardware', 'Checking this PC. This can take a minute.'),
                if (hw['error'] != null) Fact('Hardware check failed', '${hw['error']}'),
                if (hw['report'] != null) ...[
                  Fact('AI runs on', providerName((hw['inference'] as Json)['selected'] as String?)),
                  Fact('Recommended profile', '${hw['recommended_profile']}'.toUpperCase()),
                ],
                Fact('AI models', '$installed of ${state.models.length} installed'),
                Fact('Disk', '${st['disk_free_gb']} GB free'),
                for (final c in checks.where((c) => c['status'] != 'PASS')) Fact(c['name'] as String, '${c['detail']}'),
              ],
            ),
          ),
          Text('Recent jobs', style: title),
          const SizedBox(height: 10),
          if (recent.isEmpty) const Text('No finished jobs yet.'),
          for (final j in recent.take(5)) JobTile(job: j, state: state),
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
    title: 'Jobs',
    scroll: false,
    child: state.jobs.isEmpty
        ? const Center(child: Text('No jobs yet. Choose a photo in one of the photo tools to start.'))
        : ListView(
            children: [for (final j in state.jobs) JobTile(job: j, state: state)],
          ),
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
    title: 'AI Models',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Models are downloaded only when you ask for it. After that they work without internet.'),
        const SizedBox(height: 14),
        for (final m in state.models)
          Section(
            title: '${m['name']}',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Fact('Used for', _tasks(m)),
                Fact(
                  'Installed',
                  m['installed'] == true ? (m['bundled_file'] != null ? 'Yes, part of the app' : 'Yes') : 'No',
                ),
                Fact('Size', fileSize(m['file_size_bytes'] as num)),
                Fact(
                  'Free memory needed',
                  m['min_free_ram_mb'] == null ? 'Not measured' : '${m['min_free_ram_mb']} MB',
                ),
                Fact('Testing', _status[m['status']] ?? '${m['status']}'),
                Fact('Quality', '${m['quality'] ?? ''}'),
                Fact('Limits', '${m['limits'] ?? ''}'),
                Fact('License', '${m['license']}'),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Technical details'),
                  children: [
                    Fact('Version', '${m['version']}'),
                    Fact('Runs with', '${m['runtime']}'),
                    Fact('Source', '${m['source']}'),
                    Fact('SHA-256', '${m['bundled_sha256'] ?? m['sha256'] ?? 'not verified'}'),
                    Fact('Notes', '${m['notes']}'),
                  ],
                ),
                if (m['installed'] != true && m['can_install'] == true)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: ModelInstall(model: m, state: state),
                  ),
                if (m['installed'] == true)
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: () => attempt(context, () => state.verifyModel(m['id'] as String)),
                        child: const Text('Check the file'),
                      ),
                      if (m['bundled_file'] == null)
                        TextButton(
                          onPressed: () => attempt(context, () => state.removeModel(m['id'] as String)),
                          child: const Text('Remove from this PC'),
                        ),
                    ],
                  ),
              ],
            ),
          ),
      ],
    ),
  );

  static String _tasks(Json m) => [
    for (final t in (m['tasks'] as List? ?? const []))
      switch (t) {
        'photo_upscale' => 'photo upscaling',
        'photo_clean' => 'photo cleaning',
        'video_enhance' => 'video detail',
        'face_detection' => 'finding faces',
        'speech_enhancement' => 'speech (not built yet)',
        'photo_repair' => 'photo repair',
        'photo_colorize' => 'photo color',
        'video_colorize' => 'video color',
        'photo_face' => 'faces',
        _ => '$t',
      },
  ].join(', ');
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
      title: 'Hardware',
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
