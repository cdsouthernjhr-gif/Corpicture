import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';

const _sounds = XTypeGroup(
  label: 'Sound and video',
  extensions: [
    'wav', 'mp3', 'm4a', 'aac', 'flac', 'ogg', 'opus', 'wma', 'amr', 'aif', 'aiff', 'ac3', 'mka', //
    'mp4', 'mov', 'avi', 'mkv', 'mpg', 'mpeg', 'wmv', 'm4v', 'webm', '3gp', 'vob', 'mts',
  ],
);

/// What is removed. Also used on the video page.
class NoiseChoice extends StatelessWidget {
  const NoiseChoice(this.sound, this.onChanged, {super.key});
  final Json sound;
  final void Function(String key, Object value) onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('Background noise'),
      const SizedBox(height: 6),
      SegmentedButton<String>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 'off', label: Text('Keep')),
          ButtonSegment(value: 'speech', label: Text('Speech')),
          ButtonSegment(value: 'gentle', label: Text('Music')),
        ],
        selected: {sound['noise'] as String},
        onSelectionChanged: (v) => onChanged('noise', v.single),
      ),
      const SizedBox(height: 6),
      Text(switch (sound['noise']) {
        'speech' => 'AI keeps the voices and removes the rest. It damages music and singing.',
        'gentle' => 'Turns down steady noise only. Safe for music and mixed recordings.',
        _ => 'Noise is not changed.',
      }, style: mutedText(context)),
      if (sound['noise'] != 'off')
        SoundSlider('Strength', sound['strength'] as num, 0, 1, (v) => onChanged('strength', v)),
    ],
  );
}

class SoundSlider extends StatelessWidget {
  const SoundSlider(this.label, this.value, this.min, this.max, this.onChanged, {super.key, this.unit = '%'});
  final String label, unit;
  final num value;
  final double min, max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(width: 88, child: Text(label)),
      Expanded(
        child: Slider(
          value: value.toDouble(),
          min: min,
          max: max,
          divisions: unit == 'dB' ? (max - min).round() : 20,
          onChanged: (v) => onChanged((v * 100).round() / 100),
        ),
      ),
      SizedBox(
        width: 50,
        child: Text(unit == 'dB' ? '${value.round()} dB' : '${(value * 100).round()}%', textAlign: TextAlign.end),
      ),
    ],
  );
}

class AudioPage extends StatefulWidget {
  const AudioPage(this.state, {super.key});
  final AppState state;
  @override
  State<AudioPage> createState() => _AudioPageState();
}

class _AudioPageState extends State<AudioPage> {
  bool? whole; // null: whatever was made last

  AppState get s => widget.state;

  @override
  Widget build(BuildContext context) {
    final choose = FilledButton.icon(
      onPressed: () => attempt(context, () async {
        final file = await openFile(acceptedTypeGroups: [_sounds]);
        if (file != null) await s.addSound(file.path);
        return null;
      }),
      icon: const Icon(Icons.audio_file_outlined),
      label: const Text('Choose recording'),
    );
    final d = s.sound;
    if (d == null || d.facts == null) {
      return PageFrame(
        title: 'Audio Restoration',
        scroll: false,
        actions: [if (d != null) choose],
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: d == null
                  ? [
                      const Text(
                        'Remove noise, hum, hiss and clicks from a recording, or from the sound of a video. '
                        'Your original file is never changed.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 18),
                      choose,
                    ]
                  : d.error != null
                  ? [
                      SelectableText(d.error!, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      OutlinedButton(
                        onPressed: () => attempt(context, () => s.selectSound(d.id)),
                        child: const Text('Try again'),
                      ),
                    ]
                  : const [CircularProgressIndicator(), SizedBox(height: 14), Text('Listening to the recording…')],
            ),
          ),
        ),
      );
    }
    final facts = d.facts!, info = facts['info'] as Json, o = d.options;
    final muted = mutedText(context);
    void set(String key, Object? value) => s.setSound({...o, key: value});
    final mine = s.jobs.where((j) => j['media_id'] == d.id).toList();
    final previewing = mine.where((j) => j['type'] == 'audio_preview').firstOrNull;
    final results = mine.where((j) => j['type'] == 'audio_restore').toList();
    final result = results.where((j) => j['status'] == 'done' && !s.lostSounds.contains(j['id'])).firstOrNull;
    final preview =
        previewing?['status'] == 'done' &&
            !s.lostSounds.contains(previewing!['id']) &&
            (previewing['stats'] as Json?)?['before'] != null
        ? previewing
        : null;
    final busy = ['queued', 'running'].contains(previewing?['status']);
    final showWhole = preview == null || (whole ?? (result != null && (result['id'] as int) > (preview['id'] as int)));
    final shown = showWhole ? result : preview;
    final waves = shown == null ? null : s.waves(shown);
    final waiting = shown != null && waves == null;

    return PageFrame(
      title: 'Audio Restoration',
      scroll: false,
      actions: [choose],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (preview != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Wrap(
                      spacing: 6,
                      children: [
                        ChoiceChip(
                          label: const Text('Whole recording'),
                          selected: showWhole,
                          onSelected: (_) => setState(() => whole = true),
                        ),
                        ChoiceChip(
                          label: const Text('Preview'),
                          selected: !showWhole,
                          onSelected: (_) => setState(() => whole = false),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: waiting || d.playable == null || d.error != null
                          ? Center(
                              child: d.error == null ? const CircularProgressIndicator() : SelectableText(d.error!),
                            )
                          : SoundCompare(
                              key: ValueKey((d.id, shown?['id'])),
                              create: s.newSound,
                              seconds: showWhole ? (info['seconds'] as num).toDouble() : waves!.seconds,
                              start: showWhole ? 0 : waves!.start,
                              before: showWhole ? d.playable! : (shown!['stats'] as Json)['before'] as String,
                              beforePeaks: showWhole ? d.peaks : waves!.before,
                              after: waves?.path,
                              afterPeaks: waves?.after ?? const [],
                              onPosition: (t) => d.position = t,
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 18),
          SizedBox(
            width: 330,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    children: [
                      Text(fileName(facts['path'] as String), style: Theme.of(context).textTheme.titleMedium),
                      Text(
                        '${clock((info['seconds'] as num).toDouble())}  ·  ${info['audio']}  ·  ${info['sample_rate']} Hz  ·  '
                        '${info['channels'] == 1 ? 'mono' : 'stereo'}',
                        style: muted,
                      ),
                      Text(
                        facts['lufs'] == null ? 'This recording is silent.' : 'Loudness: ${facts['lufs']} LUFS',
                        style: muted,
                      ),
                      const SizedBox(height: 14),
                      NoiseChoice(o, set),
                      SoundSlider('Hiss', o['hiss'] as num, 0, 1, (v) => set('hiss', v)),
                      SoundSlider('Clarity', o['clarity'] as num, 0, 1, (v) => set('clarity', v)),
                      const SizedBox(height: 6),
                      const Text('Mains hum'),
                      const SizedBox(height: 6),
                      SegmentedButton<int>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: 0, label: Text('Keep')),
                          ButtonSegment(value: 50, label: Text('50 Hz')),
                          ButtonSegment(value: 60, label: Text('60 Hz')),
                        ],
                        selected: {o['hum'] as int},
                        onSelectionChanged: (v) => set('hum', v.single),
                      ),
                      Text(
                        facts['hum'] == null ? 'No hum was found.' : 'Hum of ${facts['hum']} Hz was found.',
                        style: muted,
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('Remove clicks and pops'),
                        value: o['clicks'] as bool,
                        onChanged: (v) => set('clicks', v),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('Bring to normal loudness'),
                        value: o['normalize'] as bool,
                        onChanged: (v) => set('normalize', v),
                      ),
                      SoundSlider('Volume', o['volume'] as num, -20, 20, (v) => set('volume', v), unit: 'dB'),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('File format'),
                        subtitle: Text('${_formats[o['format']]}  ·  ${_qualities[o['quality']]}'),
                        children: [
                          for (final (label, key, options) in [
                            ('Format', 'format', _formats),
                            ('Quality', 'quality', _qualities),
                          ])
                            Row(
                              children: [
                                SizedBox(width: 88, child: Text(label)),
                                Expanded(
                                  child: DropdownButton<String>(
                                    isExpanded: true,
                                    value: o[key] as String,
                                    items: [
                                      for (final e in options.entries)
                                        DropdownMenuItem(value: e.key, child: Text(e.value)),
                                    ],
                                    onChanged: (v) => set(key, v),
                                  ),
                                ),
                              ],
                            ),
                          Row(
                            children: [
                              Expanded(
                                child: Text('Save in: ${d.folder.isEmpty ? 'results folder' : d.folder}', style: muted),
                              ),
                              TextButton(
                                onPressed: () async {
                                  final dir = await getDirectoryPath();
                                  if (dir != null) setState(() => d.folder = dir);
                                },
                                child: const Text('Change'),
                              ),
                            ],
                          ),
                        ],
                      ),
                      for (final j in results.take(3)) JobTile(job: j, state: s, compact: true),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: busy || facts['lufs'] == null
                      ? null
                      : () => attempt(context, () async {
                          await s.previewSound();
                          setState(() => whole = false);
                          return null;
                        }),
                  child: Text(busy ? 'Making the preview…' : 'Preview 15 seconds from here'),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: () => startWork(
                    context,
                    s,
                    s.soundId!,
                    'audio_restore',
                    s.sound!.options,
                    folder: s.sound!.folder,
                    () async {
                      await s.restoreSound();
                      setState(() => whole = null);
                      return null;
                    },
                  ),
                  child: const Text('Restore recording'),
                ),
                const SizedBox(height: 8),
                if (previewing?['error'] != null && !busy) SelectableText('Preview: ${previewing!['error']}'),
                Text('Always compare with the original. Strong settings can remove faint words.', style: muted),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

const _formats = {'wav': 'WAV', 'flac': 'FLAC, smaller, no loss', 'mp3': 'MP3', 'm4a': 'M4A (AAC)'};
const _qualities = {'high': 'High quality', 'standard': 'Standard', 'small': 'Small file'};
