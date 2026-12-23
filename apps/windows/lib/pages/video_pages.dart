import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';
import 'audio_page.dart';

const _videos = XTypeGroup(
  label: 'Videos',
  extensions: [
    'mp4',
    'mov',
    'avi',
    'mkv',
    'mpg',
    'mpeg',
    'wmv',
    'm4v',
    'ts',
    'mts',
    'm2ts',
    'vob',
    'flv',
    'webm',
    '3gp',
    'dv',
  ],
);

enum VideoTool { restore, scenes, frames }

const _titles = {
  VideoTool.restore: 'Video Restoration',
  VideoTool.scenes: 'Scene Editor',
  VideoTool.frames: 'Frame Editor',
};

/// The shell of the three video pages: choosing a video and waiting for its scenes.
class VideoPage extends StatelessWidget {
  const VideoPage(this.state, this.tool, {super.key});
  final AppState state;
  final VideoTool tool;

  @override
  Widget build(BuildContext context) {
    final choose = FilledButton.icon(
      onPressed: () => attempt(context, () async {
        final file = await openFile(acceptedTypeGroups: [_videos]);
        if (file != null) await state.addMedia(file.path);
        return null;
      }),
      icon: const Icon(Icons.video_file_outlined),
      label: const Text('Choose video'),
    );
    final video = state.video;
    Widget centre(List<Widget> children) => PageFrame(
      title: _titles[tool]!,
      scroll: false,
      actions: [if (state.videoId != null) choose],
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
    if (state.videoId == null) {
      return centre([
        const Text(
          'Restore a whole video, chosen scenes or single frames. Your original file is never changed.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 18),
        choose,
      ]);
    }
    if (video == null) return centre(const [CircularProgressIndicator()]);
    if (video.scenes.isEmpty) {
      final job = state.jobs.where((j) => j['type'] == 'video_scenes' && j['media_id'] == video.id).firstOrNull;
      final waiting = ['queued', 'running'].contains(job?['status']);
      return centre([
        Text(
          waiting ? 'Looking for scenes in ${fileName(video.path)}…' : 'The scenes of this video are not known yet.',
        ),
        const SizedBox(height: 16),
        if (waiting) ...[
          LinearProgressIndicator(value: job!['status'] == 'running' ? (job['progress'] as num).toDouble() : null),
          TextButton(
            onPressed: () => attempt(context, () => state.cancelJob(job['id'] as int)),
            child: const Text('Cancel'),
          ),
        ] else ...[
          if (job?['error'] != null) SelectableText('${job!['error']}'),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => attempt(context, state.findScenes), child: const Text('Find scenes')),
        ],
      ]);
    }
    return PageFrame(
      title: _titles[tool]!,
      scroll: false,
      actions: [choose],
      child: switch (tool) {
        VideoTool.restore => _Restore(state, video),
        VideoTool.scenes => _Scenes(state, video),
        VideoTool.frames => _Frames(state, video),
      },
    );
  }
}

/// Picture on the left, options on the right. The actions stay visible below the options.
Widget _split(Widget left, List<Widget> right, [List<Widget> actions = const []]) => Row(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Expanded(child: left),
    const SizedBox(width: 18),
    SizedBox(
      width: 330,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: ListView(children: right)),
          if (actions.isNotEmpty) const SizedBox(height: 12),
          ...actions,
        ],
      ),
    ),
  ],
);

/// A full-size frame, loaded on demand. Shows the repaired version if there is one.
class _FrameView extends StatefulWidget {
  _FrameView(this.state, this.video, this.frame) : revision = video.revision;
  final int revision; // copied, because the video object itself changes
  final AppState state;
  final VideoData video;
  final int frame;
  @override
  State<_FrameView> createState() => _FrameViewState();
}

class _FrameViewState extends State<_FrameView> {
  String? path, error;
  int _request = 0;
  Timer? _wait;

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_FrameView old) {
    super.didUpdateWidget(old);
    if (old.frame != widget.frame || old.revision != widget.revision) _load();
  }

  void _load() {
    // While the slider moves, only the last position is loaded.
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 120), _fetch);
  }

  Future<void> _fetch() async {
    final request = ++_request;
    try {
      final f = await widget.state.frame(widget.video.id, widget.frame);
      if (mounted && request == _request) {
        setState(() {
          path = (f['fixed'] ?? f['path']) as String;
          error = null;
        });
      }
    } catch (e) {
      if (mounted && request == _request) setState(() => error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) => error != null
      ? Center(child: SelectableText(error!))
      : path == null
      ? const Center(child: CircularProgressIndicator())
      : PhotoView(path!);
}

class _Thumb extends StatelessWidget {
  const _Thumb(this.state, this.video, this.frame);
  final AppState state;
  final VideoData video;
  final int frame;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    key: ValueKey((video.revision, frame)),
    future: state.thumb(video, frame),
    builder: (context, s) => s.data == null
        ? const ColoredBox(color: Colors.black26, child: SizedBox.expand())
        : Image.file(
            File(s.data!),
            fit: BoxFit.contain,
            cacheWidth: 320,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
          ),
  );
}

/// Slider, single steps and the time of the current frame.
class _FrameBar extends StatelessWidget {
  const _FrameBar(this.state, this.video);
  final AppState state;
  final VideoData video;

  @override
  Widget build(BuildContext context) {
    final last = video.frames - 1;
    return Row(
      children: [
        IconButton(
          tooltip: 'Previous frame',
          onPressed: video.frame > 0 ? () => state.showFrame(video.frame - 1) : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Expanded(
          child: Slider(
            value: video.frame.toDouble(),
            max: last < 1 ? 1 : last.toDouble(),
            onChanged: last < 1 ? null : (v) => state.showFrame(v.round()),
          ),
        ),
        IconButton(
          tooltip: 'Next frame',
          onPressed: video.frame < last ? () => state.showFrame(video.frame + 1) : null,
          icon: const Icon(Icons.chevron_right),
        ),
        SizedBox(width: 150, child: Text('${video.time(video.frame)}  ·  ${video.frame}', style: mutedText(context))),
      ],
    );
  }
}

/// Color for black-and-white video is not part of a preset: the user decides that alone.
const _off = <String, dynamic>{
  'denoise': 0,
  'deblock': false,
  'fade': 0,
  'deflicker': false,
  'stabilize': false,
  'sharpen': 0,
  'brightness': 0,
  'contrast': 0,
  'saturation': 0,
  'warmth': 0,
  'enhance': false,
};
const videoPresets = <String, Map<String, dynamic>>{
  'Basic Restore': {'denoise': 1, 'fade': 0.5, 'sharpen': 0.3},
  'Natural Enhance': {'denoise': 1, 'fade': 0.3, 'deflicker': true, 'deblock': true, 'sharpen': 0.15},
  'AI Detail Recovery': {'enhance': true, 'fade': 0.3, 'deflicker': true},
  'HD Upscale': {'denoise': 1, 'deblock': true, 'fade': 0.3, 'sharpen': 0.5},
  'High Quality': {'enhance': true, 'fade': 0.5, 'deflicker': true, 'stabilize': true, 'deblock': true},
};

/// The settings of a scene, or of all scenes without their own.
class SceneSettingsPanel extends StatelessWidget {
  const SceneSettingsPanel({
    super.key,
    required this.value,
    required this.onChanged,
    required this.state,
    this.height,
    this.onHeight,
  });
  final int? height; // of the result; only for the settings of the whole video
  final ValueChanged<int?>? onHeight;
  final Json value;
  final ValueChanged<Json> onChanged;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    void set(String key, Object v) => onChanged({...value, key: v});
    Widget toggle(String key, String title, [String? hint, Object on = true, Object off = false]) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(title),
      subtitle: hint == null ? null : Text(hint),
      value: value[key] != off,
      onChanged: (v) => set(key, v ? on : off),
    );
    Widget slider(String key, String title, {double min = -1, double max = 1}) {
      final v = (value[key] as num).toDouble();
      return Row(
        children: [
          SizedBox(width: 92, child: Text(title)),
          Expanded(
            child: Slider(
              value: v,
              min: min,
              max: max,
              divisions: 20,
              onChanged: (x) => set(key, (x * 100).round() / 100),
            ),
          ),
          SizedBox(width: 40, child: Text('${(v * 100).round()}%', textAlign: TextAlign.end)),
        ],
      );
    }

    final color = state.modelById('ddcolor-tiny-fp16');
    final preset =
        videoPresets.entries
            .where(
              (e) =>
                  {..._off, ...e.value}.entries.every((x) => value[x.key] == x.value) &&
                  (onHeight == null || (e.key == 'HD Upscale') == (height == 1080)),
            )
            .where((e) => onHeight != null || e.key != 'HD Upscale')
            .firstOrNull
            ?.key ??
        'Custom';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final e in videoPresets.entries)
              ChoiceChip(
                label: Text(e.key),
                selected: preset == e.key,
                onSelected: (_) {
                  onChanged({...value, ..._off, ...e.value});
                  onHeight?.call(e.key == 'HD Upscale' ? 1080 : null);
                },
              ),
            ChoiceChip(label: const Text('Custom'), selected: preset == 'Custom', onSelected: null),
          ],
        ),
        if (preset == 'AI Detail Recovery' || preset == 'High Quality')
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Uses AI on every frame, which is very slow.', style: TextStyle(color: warningColor)),
          ),
        const SizedBox(height: 14),
        const Text('Noise'),
        const SizedBox(height: 6),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Off')),
            ButtonSegment(value: 1, label: Text('Light')),
            ButtonSegment(value: 2, label: Text('Strong')),
          ],
          selected: {value['denoise'] as int},
          onSelectionChanged: (v) => set('denoise', v.first),
        ),
        const SizedBox(height: 6),
        slider('fade', 'Faded color', min: 0),
        slider('sharpen', 'Sharpen', min: 0, max: 1.5),
        toggle('deflicker', 'Reduce flicker'),
        toggle('stabilize', 'Steady the camera', 'Crops 5% of the picture.'),
        toggle('deblock', 'Reduce compression blocks'),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Color correction'),
          children: [
            slider('brightness', 'Brightness'),
            slider('contrast', 'Contrast'),
            slider('saturation', 'Saturation'),
            slider('warmth', 'Warmth'),
          ],
        ),
        const Divider(),
        const Text('AI, very slow'),
        toggle('enhance', 'Rebuild detail', 'Several seconds for every frame.'),
        if (color != null && color['installed'] != true) ...[
          Text('Color for black-and-white video needs the ${color['name']} model.', style: mutedText(context)),
          const SizedBox(height: 8),
          ModelInstall(model: color, state: state),
        ] else ...[
          toggle('colorize', 'Color a black-and-white video', 'Colors are AI estimates.', 0.8, 0),
          if (value['colorize'] != 0) slider('colorize', 'Strength', min: 0, max: 1.5),
        ],
      ],
    );
  }
}

class _Restore extends StatefulWidget {
  const _Restore(this.state, this.video);
  final AppState state;
  final VideoData video;
  @override
  State<_Restore> createState() => _RestoreState();
}

const _qualities = {'high': 'High quality', 'standard': 'Standard', 'small': 'Small file'};
const _rates = <String?, String>{
  null: 'Original frame rate',
  '24000/1001': '23.976 fps',
  '24': '24 fps',
  '25': '25 fps',
  '30000/1001': '29.97 fps',
  '30': '30 fps',
  '50': '50 fps',
  '60000/1001': '59.94 fps',
  '60': '60 fps',
};

class _RestoreState extends State<_Restore> {
  Json get export => widget.video.options['export'] as Json;
  void _setExport(String key, Object? value) => widget.state.setVideoOption('export', {...export, key: value});

  Widget _choice<T>(String label, Map<T, String> options, String key) => Row(
    children: [
      SizedBox(width: 92, child: Text(label)),
      Expanded(
        child: DropdownButton<T>(
          isExpanded: true,
          value: export[key] as T,
          items: [for (final o in options.entries) DropdownMenuItem<T>(value: o.key, child: Text(o.value))],
          onChanged: (v) => _setExport(key, v),
        ),
      ),
    ],
  );

  String? original; // of the previewed frame

  @override
  Widget build(BuildContext context) {
    final s = widget.state, v = widget.video, o = v.options;
    final jobs = s.jobs.where((j) => j['media_id'] == v.id).toList();
    final previewing = jobs.where((j) => j['type'] == 'video_preview').firstOrNull;
    final busy = ['queued', 'running'].contains(previewing?['status']);
    final ready = !busy && previewing?['status'] == 'done' && v.previewFrame == v.frame && original != null;
    final restores = jobs.where((j) => j['type'] == 'video_restore').toList();
    final chosen = v.scenes.where((x) => x['excluded'] != true).toList();
    final frames = chosen.fold<int>(0, (n, x) => n + (x['end'] as int) - (x['start'] as int));
    final per = (previewing?['stats'] as Json?)?['seconds_per_frame'] as num?;
    final heights = {null: 'Original', 720: '720p', 1080: '1080p', 1440: '2K', 2160: '4K'};
    final muted = mutedText(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) s.estimateVideo();
    });
    final e = v.estimate;
    final short = e != null && (e['temp_gb'] as num) + (e['result_gb'] as num) + 2 > (e['disk_free_gb'] as num);

    return _split(
      Column(
        children: [
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: ready
                  ? CompareView(before: original!, after: previewing!['output_path'] as String)
                  : _FrameView(s, v, v.frame),
            ),
          ),
          _FrameBar(s, v),
        ],
      ),
      [
        Text(fileName(v.path), style: Theme.of(context).textTheme.titleMedium),
        Text('${v.info['width']} × ${v.info['height']}  ·  ${v.rate}  ·  ${v.time(v.frames)}', style: muted),
        Text(
          'Format: ${v.info['codec']}  ·  ${v.info['audio'] == null ? 'no sound' : 'sound: ${v.info['audio']}'}',
          style: muted,
        ),
        Text('Scenes to restore: ${chosen.length} of ${v.scenes.length}', style: muted),
        if (v.fixed.isNotEmpty) Text('Repaired frames: ${v.fixed.length}', style: muted),
        if (v.info['hdr'] == true)
          const Text('This is an HDR video. Its colors will look flat.', style: TextStyle(color: Color(0xFFFFC46B))),
        const SizedBox(height: 16),
        SceneSettingsPanel(
          state: s,
          value: o['settings'] as Json,
          onChanged: (x) => s.setVideoOption('settings', x),
          height: o['height'] as int?,
          onHeight: (h) => s.setVideoOption('height', h),
        ),
        const Divider(),
        const Text('Size'),
        const SizedBox(height: 6),
        DropdownButton<int?>(
          isExpanded: true,
          value: o['height'] as int?,
          items: [for (final h in heights.entries) DropdownMenuItem(value: h.key, child: Text(h.value))],
          onChanged: (h) => s.setVideoOption('height', h),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Double the frame rate'),
          subtitle: const Text('Smoother motion. Fast motion can smear.'),
          value: o['fps_factor'] == 2,
          onChanged: (x) => s.setVideoOption('fps_factor', x ? 2 : 1),
        ),
        if (chosen.length < v.scenes.length)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Save only the selected scenes'),
            subtitle: const Text('Off: other scenes stay in the video unchanged.'),
            value: o['only_selected'] as bool,
            onChanged: (x) => s.setVideoOption('only_selected', x),
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('File format'),
          subtitle: Text(
            '${export['codec'] == 'h265' ? 'H.265' : 'H.264'}  ·  '
            '${export['bitrate_kbps'] != null ? '${export['bitrate_kbps']} kbit/s' : _qualities[export['quality']]}  ·  '
            '${_rates[export['fps']]}${{'none': '  ·  no sound', 'restore': '  ·  less noise'}[export['audio']] ?? ''}',
          ),
          children: [
            _choice('Format', const {'h264': 'H.264, plays everywhere', 'h265': 'H.265, smaller, slower'}, 'codec'),
            _choice('Quality', _qualities, 'quality'),
            _choice('Data rate', const {
              null: 'By quality',
              2000: '2,000 kbit/s',
              5000: '5,000 kbit/s',
              10000: '10,000 kbit/s',
              20000: '20,000 kbit/s',
            }, 'bitrate_kbps'),
            _choice('Frame rate', _rates, 'fps'),
            _choice('Sound', const {
              'keep': 'Keep the original',
              'restore': 'Remove noise',
              'none': 'No sound',
            }, 'audio'),
            if (export['audio'] == 'restore')
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: NoiseChoice(
                  widget.video.options['sound'] as Json,
                  (key, value) =>
                      widget.state.setVideoOption('sound', {...widget.video.options['sound'] as Json, key: value}),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Save in: ${(export['folder'] as String).isEmpty ? 'results folder' : export['folder']}',
                    style: muted,
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    final dir = await getDirectoryPath();
                    if (dir != null) _setExport('folder', dir);
                  },
                  child: const Text('Change'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        for (final j in restores.take(3)) JobTile(job: j, state: s, compact: true),
      ],
      [
        OutlinedButton(
          onPressed: busy
              ? null
              : () => attempt(context, () async {
                  final f = await s.frame(v.id, v.frame);
                  original = (f['fixed'] ?? f['path']) as String;
                  await s.previewVideo();
                  return null;
                }),
          child: Text(busy ? 'Making the preview…' : 'Preview this frame'),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: chosen.isEmpty
              ? null
              : () => startWork(
                  context,
                  s,
                  s.videoId!,
                  'video_restore',
                  s.video!.options,
                  folder: '${(s.video!.options['export'] as Map?)?['folder'] ?? ''}',
                  () async {
                    await s.restoreVideo();
                    return null;
                  },
                ),
          child: const Text('Restore video'),
        ),
        const SizedBox(height: 8),
        if (previewing?['error'] != null && !busy) SelectableText('Preview: ${previewing!['error']}'),
        if (e != null)
          Text(
            'Needs up to ${((e['temp_gb'] as num) + (e['result_gb'] as num)).toStringAsFixed(1)} GB on disk '
            '(${e['disk_free_gb']} GB free) and ${e['ram_gb']} GB of memory.',
            style: short ? const TextStyle(color: warningColor) : muted,
          ),
        if (per != null && v.previewOptions == s.videoOptionsKey(v))
          Text(
            'About ${longTime(per * frames)} for the ${chosen.length == 1 ? 'scene' : 'scenes'}, at the speed of this preview.',
            style: per * frames > 3600 ? const TextStyle(color: Color(0xFFFFC46B)) : muted,
          )
        else
          Text('Make a preview to see the result and how long the video will take.', style: muted),
      ],
    );
  }
}

class _Scenes extends StatefulWidget {
  const _Scenes(this.state, this.video);
  final AppState state;
  final VideoData video;
  @override
  State<_Scenes> createState() => _ScenesState();
}

class _ScenesState extends State<_Scenes> {
  final selected = <int>{};

  @override
  Widget build(BuildContext context) {
    final s = widget.state, v = widget.video, colors = Theme.of(context).colorScheme;
    selected.retainAll(v.scenes.map((x) => x['id'] as int));
    final chosen = v.scenes.where((x) => selected.contains(x['id'])).toList();
    void pick(int id, {bool add = false}) => setState(() {
      if (!add) selected.clear();
      if (!selected.remove(id)) selected.add(id);
    });
    Future<void> change(Json body) => attempt(context, () => s.changeScenes({'ids': selected.toList(), ...body}));
    final muted = mutedText(context);

    return _split(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Timeline: every scene as wide as it is long.
          SizedBox(
            height: 34,
            child: LayoutBuilder(
              builder: (context, box) => GestureDetector(
                key: const ValueKey('timeline'),
                onTapDown: (d) {
                  final f = d.localPosition.dx / box.maxWidth * v.frames;
                  final x = v.scenes.where((x) => f >= (x['start'] as int) && f < (x['end'] as int)).firstOrNull;
                  if (x != null) pick(x['id'] as int);
                },
                child: CustomPaint(size: Size.infinite, painter: _Timeline(v, selected, colors)),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 210,
                mainAxisExtent: 186,
              ),
              itemCount: v.scenes.length,
              itemBuilder: (context, i) {
                final x = v.scenes[i], id = x['id'] as int, a = x['start'] as int, b = x['end'] as int;
                final off = x['excluded'] == true;
                return Card(
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(color: selected.contains(id) ? colors.primary : Colors.transparent, width: 2),
                  ),
                  child: InkWell(
                    key: ValueKey('scene-$id'),
                    onTap: () => pick(id),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Opacity(opacity: off ? 0.3 : 1, child: _Thumb(s, v, (a + b) ~/ 2)),
                        ),
                        Row(
                          children: [
                            Checkbox(value: selected.contains(id), onChanged: (_) => pick(id, add: true)),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${i + 1}  ·  ${v.time(a)}'),
                                  Text(
                                    off
                                        ? 'left out'
                                        : '${((b - a) / v.fps).toStringAsFixed(1)} s${x['settings'] != null ? '  ·  own settings' : ''}',
                                    style: muted.copyWith(fontSize: 12),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      [
        Row(
          children: [
            TextButton(
              onPressed: () => setState(() => selected.addAll(v.scenes.map((x) => x['id'] as int))),
              child: const Text('Select all'),
            ),
            TextButton(onPressed: selected.isEmpty ? null : () => setState(selected.clear), child: const Text('Clear')),
          ],
        ),
        const SizedBox(height: 8),
        if (chosen.isEmpty)
          Text('Select scenes to leave them out or to give them their own settings.', style: muted)
        else ...[
          Text(
            chosen.length == 1 ? 'Scene ${v.scenes.indexOf(chosen.single) + 1}' : 'Selected scenes: ${chosen.length}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Restore'),
            subtitle: const Text('Off: leave out.'),
            value: chosen.every((x) => x['excluded'] != true),
            onChanged: (x) => change({'excluded': !x}),
          ),
          Row(
            children: [
              TextButton(
                onPressed: () {
                  s.showFrame(chosen.first['start'] as int);
                  s.go(Place.frames);
                },
                child: const Text('Open frames'),
              ),
              if (chosen.length == 1 && chosen.single != v.scenes.last)
                TextButton(
                  onPressed: () => attempt(context, () => s.mergeScene(chosen.single['id'] as int)),
                  child: const Text('Join with next'),
                ),
            ],
          ),
          const Divider(),
          if (chosen.any((x) => x['settings'] != null)) ...[
            TextButton(
              onPressed: () => change({'clear_settings': true}),
              child: const Text('Use the settings of the whole video'),
            ),
            SceneSettingsPanel(
              state: s,
              value: chosen.firstWhere((x) => x['settings'] != null)['settings'] as Json,
              onChanged: (x) => change({'settings': x}),
            ),
          ] else
            OutlinedButton(
              onPressed: () => change({'settings': v.options['settings']}),
              child: const Text('Give own settings'),
            ),
        ],
        const SizedBox(height: 16),
        FilledButton(onPressed: () => s.go(Place.video), child: const Text('Continue to restoration')),
      ],
    );
  }
}

class _Timeline extends CustomPainter {
  _Timeline(this.video, this.selected, this.colors);
  final VideoData video;
  final Set<int> selected;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / video.frames;
    for (final (i, x) in video.scenes.indexed) {
      final r = Rect.fromLTRB((x['start'] as int) * k, 0, (x['end'] as int) * k - 1, size.height);
      final base = x['excluded'] == true
          ? colors.surfaceContainerHighest.withValues(alpha: 0.4)
          : i.isEven
          ? colors.primaryContainer
          : colors.secondaryContainer;
      canvas.drawRect(r, Paint()..color = selected.contains(x['id']) ? colors.primary : base);
    }
  }

  @override
  bool shouldRepaint(_Timeline old) => true;
}

class _Frames extends StatefulWidget {
  const _Frames(this.state, this.video);
  final AppState state;
  final VideoData video;
  @override
  State<_Frames> createState() => _FramesState();
}

class _FramesState extends State<_Frames> {
  int? first, last;
  bool working = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.state, v = widget.video, n = v.frame, colors = Theme.of(context).colorScheme;
    final a = first ?? n, b = (last ?? a) < a ? a : last ?? a;
    final count = b - a + 1;
    final scene = v.scenes.indexWhere((x) => n >= (x['start'] as int) && n < (x['end'] as int));
    final fixedHere = v.fixed.any((f) => f >= a && f <= b);
    Future<void> work(Future<void> Function() action) async {
      setState(() => working = true);
      await attempt(context, action);
      if (mounted) setState(() => working = false);
    }

    return _split(
      Column(
        children: [
          Expanded(
            child: Card(clipBehavior: Clip.antiAlias, child: _FrameView(s, v, n)),
          ),
          _FrameBar(s, v),
          SizedBox(
            height: 84,
            child: Row(
              children: [
                for (var f = n - 4; f <= n + 4; f++)
                  Expanded(
                    child: f < 0 || f >= v.frames
                        ? const SizedBox()
                        : InkWell(
                            key: ValueKey('frame-$f'),
                            onTap: () => s.showFrame(f),
                            child: Container(
                              margin: const EdgeInsets.symmetric(horizontal: 2),
                              decoration: BoxDecoration(
                                border: Border.all(
                                  width: 2,
                                  color: f == n
                                      ? colors.primary
                                      : first != null && f >= a && f <= b
                                      ? const Color(0xFFFFC46B)
                                      : Colors.transparent,
                                ),
                              ),
                              child: Column(
                                children: [
                                  Expanded(child: _Thumb(s, v, f)),
                                  Text(
                                    v.fixed.contains(f) ? '$f fixed' : '$f',
                                    style: const TextStyle(fontSize: 11),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
              ],
            ),
          ),
        ],
      ),
      [
        Text('Frame $n', style: Theme.of(context).textTheme.titleMedium),
        Text('${v.time(n)}  ·  Scene ${scene + 1} of ${v.scenes.length}', style: mutedText(context)),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: working ? null : () => work(() => s.editFrame(n)),
          child: const Text('Repair with photo tools'),
        ),
        const SizedBox(height: 6),
        Text('Scratches, tears, faces and color, for this frame only.', style: mutedText(context)),
        const Divider(height: 32),
        const Text('Damaged or missing frames'),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(onPressed: () => setState(() => first = n), child: Text('First: $a')),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(onPressed: () => setState(() => last = n), child: Text('Last: $b')),
            ),
          ],
        ),
        const SizedBox(height: 8),
        FilledButton.tonal(
          onPressed: working || count > 12 ? null : () => work(() => s.fixFrames({'start': a, 'end': b + 1})),
          child: Text(count == 1 ? 'Rebuild frame $a' : 'Rebuild $count frames'),
        ),
        const SizedBox(height: 6),
        Text(
          'Makes new frames from the good ones before and after. For flashes, dirt and dropouts of at most 12 frames.',
          style: mutedText(context),
        ),
        if (working) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
        if (fixedHere)
          TextButton(
            onPressed: working ? null : () => work(() => s.resetFrames(a, b + 1)),
            child: Text(count == 1 ? 'Use the original frame' : 'Use the original frames'),
          ),
        const Divider(height: 32),
        OutlinedButton(
          onPressed: n == 0 || working ? null : () => work(() => s.splitScene(n)),
          child: const Text('Start a new scene here'),
        ),
        const SizedBox(height: 6),
        Text('To give a part of a scene its own settings.', style: mutedText(context)),
        if (v.fixed.isNotEmpty) ...[
          const Divider(height: 32),
          const Text('Repaired frames'),
          Wrap(
            children: [
              for (final f in v.fixed.take(60)) TextButton(onPressed: () => s.showFrame(f), child: Text('$f')),
            ],
          ),
        ],
      ],
    );
  }
}
