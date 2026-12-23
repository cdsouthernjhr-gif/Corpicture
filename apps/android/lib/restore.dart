import 'package:material_ui/material_ui.dart';
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';

import 'app_state.dart';
import 'pcs.dart';

const _statusText = {
  'queued': 'Waiting',
  'running': 'Working',
  'interrupted': 'Paused',
  'done': 'Done',
  'failed': 'Failed',
  'cancelled': 'Cancelled',
};

/// Asks before a model is downloaded. Nothing is downloaded without this.
Future<void> askDownload(BuildContext context, AppState state, Json model) async {
  final mb = ((model['file_size_bytes'] as num) / 1e6).round(), warning = state.warning(model);
  final yes = await confirm(
    context,
    title: 'Download ${model['name']}?',
    text:
        '$mb MB from ${Uri.parse(model['download_url'] as String).host}. Wi-Fi is best.\n\n'
        'License: ${model['license']}\n\n'
        'After that it works without internet. Your photos are not sent.'
        '${warning == null ? '' : '\n\n$warning'}',
    action: 'Download $mb MB',
  );
  if (yes && context.mounted) await attempt(context, () => state.downloadModel(model));
}

/// One AI model with its download, progress and error.
class ModelTile extends StatelessWidget {
  const ModelTile(this.state, this.model, {super.key});
  final AppState state;
  final Json model;

  @override
  Widget build(BuildContext context) {
    final job = model['job'] as Json?, bundled = (model['android'] as Json)['asset'] != null;
    final mb = '${((model['file_size_bytes'] as num) / 1e6).round()} MB';
    final paused = job?['status'] == 'interrupted', warning = state.warning(model);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${model['name']}'),
          Text(
            '${_uses(model)}  ·  $mb  ·  ${bundled
                ? 'part of the app'
                : model['ready'] == true
                ? 'on this device'
                : 'not on this device'}',
            style: mutedText(context),
          ),
          Text('License: ${model['license']}', style: mutedText(context)),
          if (warning != null) Text(warning, style: const TextStyle(color: warningColor)),
          if (model['error'] != null) Text('${model['error']}', style: TextStyle(color: statusColors['failed'])),
          if (job != null) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: (job['progress'] as num).toDouble()),
            Text(
              [
                paused ? 'Paused' : 'Downloading',
                '${((job['progress'] as num) * 100).floor()}%',
                if (!paused && job['eta'] != null) 'about ${shortTime(job['eta'] as num)} left',
              ].join('  ·  '),
            ),
            if (job['note'] != null) Text('${job['note']}', style: const TextStyle(color: warningColor)),
            Wrap(
              children: [
                TextButton(
                  onPressed: () =>
                      attempt(context, () => paused ? state.downloadModel(model) : state.pauseModel(model)),
                  child: Text(paused ? 'Continue' : 'Pause'),
                ),
                TextButton(
                  onPressed: () => attempt(context, () => state.cancelModel(model)),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ] else if (model['ready'] != true)
            FilledButton.tonal(onPressed: () => askDownload(context, state, model), child: Text('Download $mb'))
          else if (!bundled)
            TextButton(
              onPressed: () async {
                final yes = await confirm(
                  context,
                  title: 'Delete this model?',
                  text: 'It can be downloaded again ($mb). Your results stay.',
                  action: 'Delete',
                );
                if (yes && context.mounted) await attempt(context, () => state.deleteModel(model));
              },
              child: const Text('Delete from this device'),
            ),
        ],
      ),
    );
  }

  static String _uses(Json m) {
    final tasks = (m['tasks'] as List).cast<String>();
    return [
      if (tasks.contains('photo_upscale')) 'Enlarge and clean photos',
      if (tasks.contains('photo_repair')) 'Repair photos',
      if (tasks.contains('photo_colorize')) 'Add color',
      if (tasks.contains('speech_enhancement')) 'Remove noise from speech',
    ].join(', ');
  }
}

/// One piece of work with what can be done with it.
class JobTile extends StatelessWidget {
  const JobTile(this.state, this.job, {super.key, this.onShow, this.named = false});
  final AppState state;
  final Json job;
  final VoidCallback? onShow;
  final bool named; // also shows the name of the file

  @override
  Widget build(BuildContext context) {
    final status = job['status'] as String, active = status == 'running' || status == 'queued';
    final progress = (job['progress'] as num).toDouble(), stats = job['stats'] as Json?;
    final here = AppState.isOurs(job), onPc = job['device_id'] != null, inCloud = AppState.inCloud(job);
    void Function() act(Future<Object?> Function() f) =>
        () => attempt(context, f);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(jobTitle(job), style: Theme.of(context).textTheme.titleSmall)),
                Text(_statusText[status] ?? status, style: TextStyle(color: statusColors[status])),
                const SizedBox(width: 8),
              ],
            ),
            if (named) Text(fileName(job['source_path'] as String), style: mutedText(context)),
            if (active || status == 'interrupted') ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: status == 'queued' ? null : progress),
              const SizedBox(height: 4),
              Text(
                [
                  '${(progress * 100).floor()}%',
                  if (status == 'running' && job['eta'] != null) 'about ${shortTime(job['eta'] as num)} left',
                ].join('  ·  '),
                style: mutedText(context),
              ),
            ],
            if (job['note'] != null) Text('${job['note']}', style: mutedText(context)),
            if (job['error'] != null)
              SelectableText('${job['error']}', style: TextStyle(color: statusColors['failed'])),
            if (status == 'done' && stats?['seconds'] != null)
              Text(
                'Made ${inCloud
                    ? 'in the cloud'
                    : onPc
                    ? 'on the PC'
                    : 'on this device'} in ${shortTime(stats!['seconds'] as num)}'
                '${stats['cost'] == null ? '' : '. Cost: ${(WorkPlace(ProcessingLocation.cloud, '')
                        ..cost = stats['cost'] as num
                        ..currency = '${stats['currency'] ?? ''}').price}'}',
                style: mutedText(context),
              ),
            Wrap(
              children: [
                if (status == 'done' && onShow != null && job['output_path'] != null)
                  TextButton(onPressed: onShow, child: const Text('Show')),
                if (status == 'done' && here && job['output_path'] != null)
                  TextButton(onPressed: act(() => state.exportResult(job)), child: const Text('Save in Downloads')),
                if (status == 'running' && AppState.canPause(job))
                  TextButton(onPressed: act(() => state.pauseJob(job)), child: const Text('Pause')),
                if (here && status == 'interrupted')
                  TextButton(onPressed: act(() => state.resumeJob(job)), child: const Text('Continue')),
                if (here && (status == 'failed' || status == 'cancelled'))
                  TextButton(
                    onPressed: act(() async {
                      if (!inCloud) {
                        await state.resumeJob(job);
                        return null;
                      }
                      final media = state.media.values
                          .expand((l) => l)
                          .where((m) => m['id'] == job['media_id'])
                          .firstOrNull;
                      if (media == null) throw AppException('Open the file again and start new work.');
                      final place = await cloudFor(state, media, job['type'] as String, job['params'] as Json);
                      if (context.mounted && await askConsent(context, state, media, place)) {
                        await state.resumeJob(job, agreed: true);
                      }
                      return null;
                    }),
                    child: const Text('Try again'),
                  ),
                if (active || status == 'interrupted')
                  TextButton(onPressed: act(() => state.cancelJob(job)), child: const Text('Cancel'))
                else
                  TextButton(
                    onPressed: () async {
                      if (status == 'done' &&
                          !await confirm(
                            context,
                            title: 'Delete this result?',
                            text: 'Copies you saved in Downloads stay. The original is not touched.',
                            action: 'Delete',
                          )) {
                        return;
                      }
                      if (context.mounted) await attempt(context, () => state.deleteJob(job));
                    },
                    child: const Text('Delete'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The functions for one photo. Each opens only when its model is on the device.
class PhotoActions extends StatelessWidget {
  const PhotoActions(this.state, this.media, {super.key});
  final AppState state;
  final Json media;

  Future<void> _open(BuildContext context, String type, Widget page) async {
    // A PC has its own models, so with one the user decides about the download later.
    final here = state.pcs.isEmpty || state.where == AppState.thisPhone;
    final model = here && !pcOnly.contains(type) ? state.modelFor(type) : null;
    if (model != null && model['ready'] != true) {
      final job = model['job'] as Json?;
      if (job == null || job['status'] == 'interrupted') return askDownload(context, state, model);
      return attempt(context, () async => 'The AI model is still being downloaded.');
    }
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final small = state.models.where((m) => m['job'] != null || m['error'] != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.pcs.isNotEmpty) WherePicker(state),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => _open(context, 'photo_upscale', EnlargePage(state, media)),
              icon: const Icon(Icons.photo_size_select_large_outlined),
              label: const Text('Enlarge or clean'),
            ),
            FilledButton.tonalIcon(
              onPressed: () => _open(context, 'photo_repair', RepairPage(state, media)),
              icon: const Icon(Icons.healing_outlined),
              label: const Text('Repair damage'),
            ),
            FilledButton.tonalIcon(
              onPressed: () => _open(context, 'photo_colorize', ColorPage(state, media)),
              icon: const Icon(Icons.palette_outlined),
              label: const Text('Add color'),
            ),
            if (state.pcs.isNotEmpty)
              FilledButton.tonalIcon(
                onPressed: () => _open(context, 'photo_face', FacePage(state, media)),
                icon: const Icon(Icons.face_retouching_natural_outlined),
                label: const Text('Restore faces'),
              ),
          ],
        ),
        for (final m in small) ModelTile(state, m),
      ],
    );
  }
}

/// Asks where, unless the user has chosen a place for all work, and starts. [back] returns to the photo, where the
/// progress is shown.
Future<void> startWork(
  BuildContext context,
  AppState state,
  Json media,
  String type,
  Json params, {
  bool back = true,
}) async {
  var pc = state.pcs.any((pc) => pc['id'] == state.where) ? state.where : null;
  final decided =
      params['into_video'] == true || pc != null || state.where == AppState.thisPhone && !pcOnly.contains(type);
  if (params['into_video'] == true) pc = null;
  WorkPlace? cloud;
  if (!decided) {
    final place = await askWhere(context, state, media, type, params);
    if (place == null || !context.mounted) return;
    pc = place.pc;
    if (place.location == ProcessingLocation.cloud) cloud = place;
    final model = pc == null ? state.neededModel(type, params) : null;
    if (model != null && model['ready'] != true) {
      await askDownload(context, state, model);
      if (context.mounted) await attempt(context, () async => 'Start again when the AI model is on this phone.');
      return;
    }
  }
  await attempt(context, () async {
    var agreed = false;
    if (state.goesToCloud(pc)) {
      cloud ??= await cloudFor(state, media, type, params);
      if (!context.mounted || !await askConsent(context, state, media, cloud!)) return null;
      agreed = true;
    }
    await state.restore(media, type, params, pc: pc, agreed: agreed);
    if (back && context.mounted) Navigator.pop(context);
    return null;
  });
}

class EnlargePage extends StatefulWidget {
  const EnlargePage(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<EnlargePage> createState() => _EnlargePageState();
}

class _EnlargePageState extends State<EnlargePage> {
  late final int width = widget.media['width'] as int, height = widget.media['height'] as int;
  late int scale = _fits(2) ? 2 : 1;
  bool _fits(int s) => width * height * s * s <= maxResultPixels;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Enlarge or clean')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          RadioGroup<int>(
            groupValue: scale,
            onChanged: (v) => setState(() => scale = v!),
            child: Column(
              children: [
                for (final (s, name) in const [
                  (1, 'Clean, same size'),
                  (2, 'Twice as large'),
                  (4, 'Four times as large'),
                ])
                  RadioListTile(
                    value: s,
                    enabled: _fits(s),
                    contentPadding: EdgeInsets.zero,
                    title: Text(name),
                    subtitle: Text(_fits(s) ? '${width * s} × ${height * s} pixels' : 'Too large for this device'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'AI removes grain and blur and draws fine detail itself. '
            'Small faces and text can look different from the original. Large photos take many minutes.',
            style: mutedText(context),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: () => startWork(context, widget.state, widget.media, 'photo_upscale', {'scale': scale}),
            child: const Text('Start'),
          ),
        ],
      ),
    ),
  );
}

class RepairPage extends StatefulWidget {
  const RepairPage(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<RepairPage> createState() => _RepairPageState();
}

class _RepairPageState extends State<RepairPage> {
  final strokes = <Stroke>[];
  late final size = Size((widget.media['width'] as int).toDouble(), (widget.media['height'] as int).toDouble());
  double brush = 0.03; // of the longest side
  bool erase = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Repair damage'),
      actions: [
        IconButton(
          tooltip: 'Undo',
          onPressed: strokes.isEmpty ? null : () => setState(strokes.removeLast),
          icon: const Icon(Icons.undo),
        ),
        IconButton(
          tooltip: 'Remove all marks',
          onPressed: strokes.isEmpty ? null : () => setState(strokes.clear),
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: MaskPainter(
              path: widget.media['path'] as String,
              size: size,
              strokes: strokes,
              brush: size.longestSide * brush,
              erase: erase,
              enabled: true,
              onChanged: () => setState(() {}),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Paint over scratches, tears and stains. Two fingers zoom and move.', style: mutedText(context)),
                Row(
                  children: [
                    const Text('Brush'),
                    Expanded(
                      child: Slider(value: brush, min: 0.004, max: 0.12, onChanged: (v) => setState(() => brush = v)),
                    ),
                    FilterChip(
                      label: const Text('Eraser'),
                      selected: erase,
                      onSelected: (v) => setState(() => erase = v),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                FilledButton(
                  onPressed: strokes.every((s) => s.erase)
                      ? null
                      : () => startWork(context, widget.state, widget.media, 'photo_repair', {
                          'strokes': [for (final s in strokes) s.toJson()],
                        }),
                  child: const Text('Repair the marked places'),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class ColorPage extends StatefulWidget {
  const ColorPage(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<ColorPage> createState() => _ColorPageState();
}

class _ColorPageState extends State<ColorPage> {
  double strength = 1, saturation = 0, warmth = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Add color')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SettingSlider('Strength', strength, 0, 1, (v) => setState(() => strength = v)),
          SettingSlider('Saturation', saturation, -1, 1, (v) => setState(() => saturation = v)),
          SettingSlider('Warmth', warmth, -1, 1, (v) => setState(() => warmth = v)),
          const SizedBox(height: 12),
          Text(
            'The colors are guesses by AI. They can be different from the real colors of clothes, skin and places.',
            style: mutedText(context),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: () => startWork(context, widget.state, widget.media, 'photo_colorize', {
              'strength': strength,
              'saturation': saturation,
              'warmth': warmth,
            }),
            child: const Text('Start'),
          ),
        ],
      ),
    ),
  );
}

class SettingSlider extends StatelessWidget {
  const SettingSlider(this.label, this.value, this.min, this.max, this.onChanged, {super.key, this.unit = '%'});
  final String label, unit;
  final num value;
  final double min, max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(width: 84, child: Text(label)),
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
        width: 52,
        child: Text(unit == 'dB' ? '${value.round()} dB' : '${(value * 100).round()}%', textAlign: TextAlign.end),
      ),
    ],
  );
}

/// Sound of a recording or a video: settings, a preview, and listening before and after.
class SoundPanel extends StatefulWidget {
  const SoundPanel(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<SoundPanel> createState() => _SoundPanelState();
}

class _SoundPanelState extends State<SoundPanel> {
  Json sound = {...defaultSound};
  double position = 0;
  int? shown; // the chosen result; null: the last one

  AppState get state => widget.state;
  Json get media => widget.media;
  void set(String key, Object value) => setState(() => sound = {...sound, key: value});

  static List<double> _peaks(Object? v) => [for (final x in v as List? ?? const []) (x as num).toDouble()];

  @override
  Widget build(BuildContext context) {
    final video = media['kind'] == 'video', muted = mutedText(context);
    final seconds = (((media['info'] as Json?)?['seconds'] ?? 0) as num).toDouble();
    final jobs = state.jobs.where((j) => j['media_id'] == media['id']).toList();
    final done = jobs.where((j) => j['status'] == 'done' && (j['stats'] as Json?)?['peaks'] != null);
    final result = done.where((j) => j['id'] == shown).firstOrNull ?? done.firstOrNull;
    final stats = result?['stats'] as Json?, preview = result?['type'] == 'audio_preview';
    final busy = jobs.any((j) => j['type'] == 'audio_preview' && const ['queued', 'running'].contains(j['status']));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (seconds > 0)
          SizedBox(
            height: result == null ? 150 : 270,
            child: SoundCompare(
              key: ValueKey((media['id'], result?['id'])),
              create: state.newSound,
              seconds: ((stats?['length'] ?? seconds) as num).toDouble(),
              start: preview ? ((result!['params'] as Json)['start'] as num).toDouble() : 0,
              before: (preview ? stats!['before'] : media['path']) as String,
              beforePeaks: _peaks(stats?['peaks']),
              after: result?['output_path'] as String?,
              afterPeaks: _peaks(stats?['peaks_after']),
              onPosition: (t) => position = t,
            ),
          ),
        if (preview) Text('This is the preview of 15 seconds.', style: muted),
        const SizedBox(height: 12),
        for (final j in jobs)
          JobTile(state, j, key: ValueKey(j['id']), onShow: () => setState(() => shown = j['id'] as int)),
        const SizedBox(height: 6),
        if (!video && state.pcs.isNotEmpty) WherePicker(state),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'off', label: Text('Keep noise')),
            ButtonSegment(value: 'speech', label: Text('Speech')),
            ButtonSegment(value: 'gentle', label: Text('Music')),
          ],
          selected: {sound['noise'] as String},
          onSelectionChanged: (v) => set('noise', v.single),
        ),
        const SizedBox(height: 6),
        Text(switch (sound['noise']) {
          'speech' => 'AI keeps the voices and removes the rest. It damages music and singing.',
          'gentle' => 'Turns down steady noise only. Safe for music and mixed recordings.',
          _ => 'Background noise is not changed.',
        }, style: muted),
        if (sound['noise'] != 'off')
          SettingSlider('Strength', sound['strength'] as num, 0, 1, (v) => set('strength', v)),
        SettingSlider('Hiss', sound['hiss'] as num, 0, 1, (v) => set('hiss', v)),
        SettingSlider('Clarity', sound['clarity'] as num, 0, 1, (v) => set('clarity', v)),
        SettingSlider('Volume', sound['volume'] as num, -20, 20, (v) => set('volume', v), unit: 'dB'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Remove mains hum if there is any'),
          value: sound['hum'] != 0,
          onChanged: (v) => set('hum', v ? -1 : 0),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Bring to normal loudness'),
          value: sound['normalize'] as bool,
          onChanged: (v) => set('normalize', v),
        ),
        if (!video)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Small file (M4A)'),
            subtitle: const Text('Otherwise WAV, without loss'),
            value: sound['format'] == 'm4a',
            onChanged: (v) => set('format', v ? 'm4a' : 'wav'),
          ),
        const SizedBox(height: 8),
        // A preview is short, so it is always made here.
        OutlinedButton(
          onPressed: busy
              ? null
              : () => attempt(context, () async {
                  // Not past the end, so that there is something to hear.
                  final start = position.clamp(0.0, seconds > 15 ? seconds - 15 : 0.0);
                  await state.restore(media, 'audio_preview', {'sound': sound, 'start': start});
                  if (mounted) setState(() => shown = null);
                  return null;
                }),
          child: Text(busy ? 'Making the preview…' : 'Preview 15 seconds'),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: () async {
            final work = {'sound': sound, if (video) 'into_video': true};
            await startWork(context, state, media, 'audio_restore', work, back: false);
            if (mounted) setState(() => shown = null);
          },
          child: Text(video ? 'Clean the sound of the video' : 'Restore recording'),
        ),
        const SizedBox(height: 6),
        Text(
          video
              ? 'The pictures of the video are copied without any change. Restoring them needs a Windows PC.'
              : 'Always compare with the original. Strong settings can remove faint words.',
          style: muted,
        ),
      ],
    );
  }
}
