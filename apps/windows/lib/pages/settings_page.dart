import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';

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
        Section(title: 'Used space', child: _StorageUse(s)),
        const Section(
          title: 'Privacy',
          child: Text(
            'Everything runs on this PC. The app does not send your photos anywhere. '
            'With the Device Bridge, only phones you paired get back the results of files they sent.',
          ),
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

class _StorageUse extends StatefulWidget {
  const _StorageUse(this.state);
  final AppState state;
  @override
  State<_StorageUse> createState() => _StorageUseState();
}

class _StorageUseState extends State<_StorageUse> {
  Json? use;
  bool busy = false;

  Future<void> _measure() async {
    setState(() => busy = true);
    await attempt(context, () async {
      use = await widget.state.storage();
      return null;
    });
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final mb = use?['mb'] as Json?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (mb != null) ...[
          Fact('App data folder', '${use!['folder']}'),
          for (final (key, label) in const [
            ('results', 'Results'),
            ('models', 'AI models'),
            ('temporary', 'Temporary files'),
            ('previews', 'Video previews'),
            ('received', 'Files from phones'),
            ('backups', 'Backups of the project list'),
            ('logs', 'Logs'),
          ])
            Fact(label, fileSize((mb[key] as num) * 1e6)),
          const SizedBox(height: 10),
        ],
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(onPressed: busy ? null : _measure, child: Text(busy ? 'Measuring…' : 'Measure')),
            if (use != null)
              TextButton(
                onPressed: () => showInFolder('${use!['logs']}/restoreai.log'),
                child: const Text('Show the log file'),
              ),
          ],
        ),
      ],
    );
  }
}
