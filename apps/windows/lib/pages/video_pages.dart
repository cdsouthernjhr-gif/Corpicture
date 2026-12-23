import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';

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

TextStyle _muted(BuildContext c) => TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant);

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
        SizedBox(width: 150, child: Text('${video.time(video.frame)}  ·  ${video.frame}', style: _muted(context))),
      ],
    );
  }
}

/// The settings of a scene, or of all scenes without their own.
class SceneSettingsPanel extends StatelessWidget {
  const SceneSettingsPanel({super.key, required this.value, required this.onChanged, required this.state});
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
          Text('Color for black-and-white video needs the ${color['name']} model.', style: _muted(context)),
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

class _RestoreState extends State<_Restore> {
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
    final muted = _muted(context);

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
        Text('Scenes to restore: ${chosen.length} of ${v.scenes.length}', style: muted),
        if (v.fixed.isNotEmpty) Text('Repaired frames: ${v.fixed.length}', style: muted),
        if (v.info['hdr'] == true)
          const Text('This is an HDR video. Its colors will look flat.', style: TextStyle(color: Color(0xFFFFC46B))),
        const SizedBox(height: 16),
        SceneSettingsPanel(state: s, value: o['settings'] as Json, onChanged: (x) => s.setVideoOption('settings', x)),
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
          onPressed: chosen.isEmpty ? null : () => attempt(context, s.restoreVideo),
          child: const Text('Restore video'),
        ),
        const SizedBox(height: 8),
        if (previewing?['error'] != null && !busy) SelectableText('Preview: ${previewing!['error']}'),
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
    final muted = _muted(context);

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
                  s.go(framesPage);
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
        FilledButton(onPressed: () => s.go(videoPage), child: const Text('Continue to restoration')),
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
        Text('${v.time(n)}  ·  Scene ${scene + 1} of ${v.scenes.length}', style: _muted(context)),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: working ? null : () => work(() => s.editFrame(n)),
          child: const Text('Repair with photo tools'),
        ),
        const SizedBox(height: 6),
        Text('Scratches, tears, faces and color, for this frame only.', style: _muted(context)),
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
          style: _muted(context),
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
        Text('To give a part of a scene its own settings.', style: _muted(context)),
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
