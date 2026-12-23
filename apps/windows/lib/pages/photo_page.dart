import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../face_picker.dart';
import '../widgets.dart';

const _photos = XTypeGroup(label: 'Photos', extensions: ['jpg', 'jpeg', 'png', 'bmp', 'tif', 'tiff', 'webp']);

Future<void> pickPhoto(BuildContext context, AppState state) => attempt(context, () async {
  final file = await openFile(acceptedTypeGroups: [_photos]);
  if (file != null) await state.addMedia(file.path);
  return null;
});

enum PhotoTool {
  restore(
    'Photo Restoration',
    'Repair scratches and tears, or clean noise and blur. Your original file is never changed.',
  ),
  colorize(
    'Photo Colorization',
    'Add estimated colors to a black-and-white photo. Your original file is never changed.',
  ),
  faces(
    'Face Restoration',
    'Sharpen blurred faces. The AI rebuilds them, so compare carefully. Your original file is never changed.',
  ),
  upscale('Photo Upscaling', 'Make a small photo larger and sharper. Your original file is never changed.');

  const PhotoTool(this.title, this.intro);
  final String title, intro;
}

/// Common colors of skin, hair, clothes and nature. Mid-tones, because the photo keeps its own light.
const _swatches = [
  ('Light skin', '#dcac8c'),
  ('Tan skin', '#b98058'),
  ('Dark skin', '#80533a'),
  ('Lips', '#b8605c'),
  ('Brown', '#7a5230'),
  ('Blond', '#c8a466'),
  ('Red', '#c03028'),
  ('Orange', '#d97a28'),
  ('Yellow', '#dcc04a'),
  ('Green', '#4c8a44'),
  ('Teal', '#2f8a88'),
  ('Sky blue', '#7fb2dc'),
  ('Blue', '#3058b0'),
  ('Navy', '#2a3a68'),
  ('Purple', '#7a4c9c'),
  ('Pink', '#dc8aa8'),
  ('Gray', '#808080'),
];

/// One page for all photo tools: the photo on the left, the tool's options on the right.
class PhotoPage extends StatefulWidget {
  const PhotoPage(this.state, this.tool, {super.key});
  final AppState state;
  final PhotoTool tool;
  @override
  State<PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<PhotoPage> {
  bool clean = false;
  double strength = 0.8, warmth = 0, saturation = 0;
  String size = '4x'; // of the upscaled photo
  bool keepAspect = true;
  final _w = TextEditingController(), _h = TextEditingController();
  double brush = 0;
  bool erase = false, marking = false, finding = false;

  AppState get s => widget.state;
  // Face restoration
  List<Json>? faces;
  final chosen = <int>{};
  String? faceError;
  double faceStrength = 0.8;

  // Changing colors by hand
  String color = _swatches.first.$2;
  double tintStrength = 1;

  @override
  void dispose() {
    _w.dispose();
    _h.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (widget.tool == PhotoTool.faces && s.media != null) _findFaces();
  }

  Future<void> _findFaces() async {
    try {
      final found = await s.findFaces(s.mediaId!);
      if (!mounted) return;
      setState(() {
        faces = found;
        chosen.addAll([
          for (final (i, f) in found.indexed)
            if (f['small'] != true) i,
        ]);
      });
    } catch (e) {
      if (mounted) setState(() => faceError = '$e');
    }
  }

  bool get tinting => widget.tool == PhotoTool.colorize && s.recolor;
  bool get repairing => widget.tool == PhotoTool.restore && !clean;

  bool _mine(Json j) => switch (widget.tool) {
    PhotoTool.restore => j['type'] == 'photo_repair' || (j['type'] == 'photo_upscale' && j['params']['scale'] == 1),
    PhotoTool.colorize => j['type'] == (s.recolor ? 'photo_tint' : 'photo_colorize'),
    PhotoTool.faces => j['type'] == 'photo_face',
    PhotoTool.upscale => j['type'] == 'photo_upscale' && j['params']['scale'] != 1,
  };

  Future<void> _start(String type, Json params) async {
    await startWork(context, s, s.mediaId!, type, params, () async {
      await s.startJob(type, params);
      return null;
    });
    if (mounted) setState(() => marking = false);
  }

  @override
  Widget build(BuildContext context) {
    final media = s.media;
    final choose = FilledButton.icon(
      onPressed: () => pickPhoto(context, s),
      icon: const Icon(Icons.add_photo_alternate_outlined),
      label: const Text('Choose photo'),
    );
    if (media == null) {
      return PageFrame(
        title: widget.tool.title,
        scroll: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [Text(widget.tool.intro), const SizedBox(height: 18), choose],
          ),
        ),
      );
    }
    final width = media['width'] as int, height = media['height'] as int;
    if (brush == 0) brush = ((width > height ? width : height) / 60).clamp(4, 400).toDouble();
    final path = media['path'] as String;
    final jobs = s.jobs.where((j) => j['media_id'] == media['id'] && _mine(j)).toList();
    final latest = jobs.firstOrNull;
    final done = latest?['status'] == 'done' ? latest : null;
    final waiting = ['queued', 'running'].contains(latest?['status']);
    final marks = s.marksFor(media['id'] as int);
    final showResult = done != null && !marking;
    final model = switch (widget.tool) {
      PhotoTool.restore when repairing => s.modelById('lama-opencv'),
      PhotoTool.faces => s.modelById('gfpgan-1.4'),
      PhotoTool.colorize when !tinting => s.modelById('ddcolor-tiny-fp16'),
      _ => null,
    };
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);

    return PageFrame(
      title: widget.tool.title,
      scroll: false,
      actions: [choose],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: showResult
                  ? CompareView(before: path, after: done['output_path'] as String)
                  : repairing
                  ? MaskPainter(
                      path: path,
                      size: Size(width.toDouble(), height.toDouble()),
                      strokes: marks.strokes,
                      suggestion: marks.suggestion,
                      brush: brush,
                      erase: erase,
                      enabled: !waiting,
                      onChanged: s.marksChanged,
                    )
                  : tinting
                  ? MaskPainter(
                      path: path,
                      size: Size(width.toDouble(), height.toDouble()),
                      strokes: marks.colorStrokes,
                      color: color,
                      brush: brush,
                      erase: erase,
                      enabled: !waiting,
                      onChanged: s.marksChanged,
                    )
                  : widget.tool == PhotoTool.faces
                  ? FacePicker(
                      path: path,
                      size: Size(width.toDouble(), height.toDouble()),
                      faces: faces ?? const [],
                      chosen: chosen,
                      onTap: (i) => setState(() => chosen.contains(i) ? chosen.remove(i) : chosen.add(i)),
                    )
                  : PhotoView(path),
            ),
          ),
          const SizedBox(width: 18),
          SizedBox(
            width: 320,
            child: ListView(
              children: [
                Text(fileName(path), style: Theme.of(context).textTheme.titleMedium),
                Text('$width × $height  ·  ${s.project!['name']}', style: muted),
                const SizedBox(height: 18),
                if (widget.tool == PhotoTool.restore) ...[
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Repair')),
                      ButtonSegment(value: true, label: Text('Clean')),
                    ],
                    selected: {clean},
                    onSelectionChanged: (v) => setState(() {
                      clean = v.first;
                      marking = true;
                    }),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.tool == PhotoTool.colorize) ...[
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('AI color')),
                      ButtonSegment(value: true, label: Text('By hand')),
                    ],
                    selected: {s.recolor},
                    onSelectionChanged: (v) {
                      marking = false;
                      s.recolor = v.first;
                      s.marksChanged();
                    },
                  ),
                  const SizedBox(height: 16),
                ],
                if (model != null && model['installed'] != true) ...[
                  Text('This tool needs the ${model['name']} model. It is downloaded once.'),
                  const SizedBox(height: 12),
                  ModelInstall(model: model, state: s),
                ] else
                  ...switch (widget.tool) {
                    PhotoTool.restore when repairing => _repair(media, marks, waiting, showResult, muted),
                    PhotoTool.restore => _clean(waiting, muted),
                    PhotoTool.faces => _faces(waiting, showResult, muted),
                    PhotoTool.colorize when tinting => _tint(width, marks, waiting, showResult, muted),
                    PhotoTool.colorize => _colorize(waiting, muted),
                    PhotoTool.upscale => _upscale(width, height, waiting, muted),
                  },
                const SizedBox(height: 20),
                if (media['frame_of'] != null) ...[
                  FilledButton.tonal(
                    onPressed: () =>
                        attempt(context, () => s.useInVideo(showResult ? done['output_path'] as String : path)),
                    child: Text('Use as frame ${media['frame_index']} of the video'),
                  ),
                  const SizedBox(height: 12),
                ],
                if (showResult) ...[
                  if (done['type'] == 'photo_colorize') ...[
                    OutlinedButton(
                      onPressed: () {
                        s.recolor = true;
                        attempt(context, () => s.addMedia(done['output_path'] as String));
                      },
                      child: const Text('Correct colors by hand'),
                    ),
                    const SizedBox(height: 8),
                  ],
                  OutlinedButton(
                    onPressed: () => attempt(context, () => s.addMedia(done['output_path'] as String)),
                    child: const Text('Continue with this result'),
                  ),
                  const SizedBox(height: 12),
                ],
                for (final j in jobs.take(4)) _JobSummary(j, s),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _repair(Json media, DamageMarks marks, bool waiting, bool showResult, TextStyle muted) {
    if (showResult) {
      return [
        OutlinedButton(onPressed: () => setState(() => marking = true), child: const Text('Change the marked areas')),
        const SizedBox(height: 12),
        Text('Marked areas were filled in by AI. They are not the original detail.', style: muted),
      ];
    }
    final id = media['id'] as int;
    Future<void> find(double? sensitivity) async {
      setState(() => finding = true);
      await attempt(context, () => s.suggestDamage(id, sensitivity));
      if (mounted) setState(() => finding = false);
    }

    return [
      Text('Paint over scratches, tears and stains. Scroll to zoom, drag with the right button to move.', style: muted),
      const SizedBox(height: 14),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, icon: Icon(Icons.brush_outlined), label: Text('Mark')),
          ButtonSegment(value: true, icon: Icon(Icons.auto_fix_normal_outlined), label: Text('Erase')),
        ],
        selected: {erase},
        onSelectionChanged: (v) => setState(() => erase = v.first),
      ),
      const SizedBox(height: 10),
      Text('Brush size: ${brush.round()} px'),
      Slider(
        value: brush,
        min: 2,
        max: ((media['width'] as int) / 5).clamp(40, 1000).toDouble(),
        onChanged: (v) => setState(() => brush = v),
      ),
      Row(
        children: [
          TextButton(
            onPressed: marks.strokes.isEmpty || waiting
                ? null
                : () {
                    marks.strokes.removeLast();
                    s.marksChanged();
                  },
            child: const Text('Undo'),
          ),
          TextButton(
            onPressed: (marks.strokes.isEmpty && !marks.auto) || waiting
                ? null
                : () {
                    marks.strokes.clear();
                    find(null);
                  },
            child: const Text('Clear all'),
          ),
        ],
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Find scratches and cracks'),
        subtitle: const Text('Can miss some and can mark real lines. Add with the brush and erase mistakes.'),
        value: marks.auto,
        onChanged: finding || waiting ? null : (v) => find(v ? marks.sensitivity : null),
      ),
      if (marks.auto)
        SegmentedButton<double>(
          segments: const [
            ButtonSegment(value: 0.3, label: Text('Few')),
            ButtonSegment(value: 0.5, label: Text('Normal')),
            ButtonSegment(value: 0.8, label: Text('Many')),
          ],
          selected: {marks.sensitivity},
          onSelectionChanged: finding || waiting ? null : (v) => find(v.first),
        ),
      if (finding) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
      const SizedBox(height: 14),
      FilledButton(
        onPressed: marks.isEmpty || waiting || finding ? null : () => _start('photo_repair', marks.toJson()),
        child: const Text('Repair marked areas'),
      ),
    ];
  }

  List<Widget> _faces(bool waiting, bool showResult, TextStyle muted) {
    if (faceError != null) return [SelectableText(faceError!)];
    final found = faces;
    if (found == null) return const [Text('Looking for faces…'), SizedBox(height: 10), LinearProgressIndicator()];
    if (found.isEmpty) return const [Text('No face was found in this photo.')];
    final small = [
      for (final i in chosen)
        if (found[i]['small'] == true) i,
    ].length;
    return [
      if (showResult) ...[
        OutlinedButton(onPressed: () => setState(() => marking = true), child: const Text('Change the selected faces')),
        const SizedBox(height: 12),
      ] else ...[
        Text('Faces selected: ${chosen.length} of ${found.length}. Click a face to select or skip it.'),
        const SizedBox(height: 14),
        Text('Strength: ${(faceStrength * 100).round()}%'),
        Slider(value: faceStrength, min: 0.1, divisions: 9, onChanged: (v) => setState(() => faceStrength = v)),
        if (small > 0)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'A very small face is selected. The AI has to invent most of it, so it can become another person.',
              style: TextStyle(color: Color(0xFFFFC46B)),
            ),
          ),
        FilledButton(
          onPressed: chosen.isEmpty || waiting
              ? null
              : () => _start('photo_face', {'strength': faceStrength, 'faces': chosen.toList()..sort()}),
          child: const Text('Restore faces'),
        ),
        const SizedBox(height: 14),
      ],
      Text(
        'The AI rebuilds each face. If the photo is very blurred, the result can look like someone else. Keep the original.',
        style: muted,
      ),
    ];
  }

  List<Widget> _tint(int width, DamageMarks marks, bool waiting, bool showResult, TextStyle muted) {
    if (showResult) {
      return [
        OutlinedButton(onPressed: () => setState(() => marking = true), child: const Text('Change the painted areas')),
      ];
    }
    final strokes = marks.colorStrokes;
    return [
      Text('Choose a color and paint over an area. Light and shadow stay the same.', style: muted),
      const SizedBox(height: 14),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (name, hex) in _swatches)
            Tooltip(
              message: name,
              child: InkWell(
                key: ValueKey(hex),
                customBorder: const CircleBorder(),
                onTap: () => setState(() {
                  color = hex;
                  erase = false;
                }),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: hexColor(hex),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: hex == color && !erase ? Colors.white : Colors.white24,
                      width: hex == color && !erase ? 3 : 1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 14),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, icon: Icon(Icons.brush_outlined), label: Text('Paint')),
          ButtonSegment(value: true, icon: Icon(Icons.auto_fix_normal_outlined), label: Text('Erase')),
        ],
        selected: {erase},
        onSelectionChanged: (v) => setState(() => erase = v.first),
      ),
      const SizedBox(height: 10),
      Text('Brush size: ${brush.round()} px'),
      Slider(
        value: brush,
        min: 2,
        max: (width / 5).clamp(40, 1000).toDouble(),
        onChanged: (v) => setState(() => brush = v),
      ),
      Text('Color strength: ${(tintStrength * 100).round()}%'),
      Slider(value: tintStrength, min: 0.1, divisions: 9, onChanged: (v) => setState(() => tintStrength = v)),
      Row(
        children: [
          TextButton(
            onPressed: strokes.isEmpty || waiting
                ? null
                : () {
                    strokes.removeLast();
                    s.marksChanged();
                  },
            child: const Text('Undo'),
          ),
          TextButton(
            onPressed: strokes.isEmpty || waiting
                ? null
                : () {
                    strokes.clear();
                    s.marksChanged();
                  },
            child: const Text('Clear all'),
          ),
        ],
      ),
      const SizedBox(height: 8),
      FilledButton(
        onPressed: strokes.every((x) => x.erase) || waiting
            ? null
            : () => _start('photo_tint', {
                'strength': tintStrength,
                'strokes': [for (final x in strokes) x.toJson()],
              }),
        child: const Text('Apply colors'),
      ),
    ];
  }

  List<Widget> _clean(bool waiting, TextStyle muted) => [
    Text('Reduces noise, slight blur and JPEG blocks. The size stays the same.', style: muted),
    const SizedBox(height: 14),
    FilledButton(
      onPressed: waiting ? null : () => _start('photo_upscale', {'scale': 1}),
      child: const Text('Clean photo'),
    ),
    const SizedBox(height: 14),
    Text('Skin and hair can become smoother than in reality. Compare faces before you keep the result.', style: muted),
  ];

  static const _looks = {'Natural': (0.8, 0.0, 0.0), 'Soft': (0.55, -0.1, 0.1), 'Vivid': (1.1, 0.4, 0.1)};

  List<Widget> _colorize(bool waiting, TextStyle muted) {
    final look = _looks.entries.where((e) => e.value == (strength, saturation, warmth)).firstOrNull?.key ?? 'Custom';
    return [
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final e in _looks.entries)
            ChoiceChip(
              label: Text(e.key),
              selected: look == e.key,
              onSelected: (_) => setState(() {
                strength = e.value.$1;
                saturation = e.value.$2;
                warmth = e.value.$3;
              }),
            ),
          ChoiceChip(label: const Text('Custom'), selected: look == 'Custom', onSelected: null),
        ],
      ),
      const SizedBox(height: 14),
      Text('Intensity: ${(strength * 100).round()}%'),
      Slider(
        value: strength,
        max: 1.5,
        divisions: 30,
        onChanged: (v) => setState(() => strength = (v * 100).round() / 100),
      ),
      Text('Saturation: ${(saturation * 100).round()}%'),
      Slider(
        value: saturation,
        min: -1,
        divisions: 20,
        onChanged: (v) => setState(() => saturation = (v * 100).round() / 100),
      ),
      Text(
        warmth == 0 ? 'Tone: neutral' : 'Tone: ${(warmth.abs() * 100).round()}% ${warmth > 0 ? 'warmer' : 'cooler'}',
      ),
      Slider(value: warmth, min: -1, divisions: 20, onChanged: (v) => setState(() => warmth = (v * 100).round() / 100)),
      const SizedBox(height: 10),
      FilledButton(
        onPressed: waiting
            ? null
            : () => _start('photo_colorize', {'strength': strength, 'saturation': saturation, 'warmth': warmth}),
        child: const Text('Add color'),
      ),
      const SizedBox(height: 14),
      Text(
        'Colors are estimated by AI. They are not the verified original colors, and clothes are often wrong.',
        style: muted,
      ),
    ];
  }

  static const _boxes = {'HD': (1280, 720), 'Full HD': (1920, 1080), '4K': (3840, 2160)};

  /// The settings for the chosen size, and the size of the result; null while the numbers are incomplete.
  (Json, int, int)? _target(int width, int height) {
    if (size.endsWith('x')) {
      final n = int.parse(size[0]);
      return ({'scale': n}, width * n, height * n);
    }
    var (w, h) = switch (_boxes[size]) {
      (final a, final b) => height > width ? (b, a) : (a, b), // upright photos get an upright box
      _ => (int.tryParse(_w.text) ?? 0, int.tryParse(_h.text) ?? 0),
    };
    if ((w == 0 && h == 0) || (!keepAspect && (w == 0 || h == 0)) || (w != 0 && w < 16) || (h != 0 && h < 16)) {
      return null;
    }
    final json = {'width': w == 0 ? null : w, 'height': h == 0 ? null : h, 'keep_aspect': keepAspect};
    if (keepAspect) {
      final fx = w == 0 ? double.infinity : w / width, fy = h == 0 ? double.infinity : h / height;
      final f = fx < fy ? fx : fy;
      (w, h) = ((width * f).round(), (height * f).round());
    }
    return (json, w, h);
  }

  List<Widget> _upscale(int width, int height, bool waiting, TextStyle muted) {
    final target = _target(width, height);
    final tooLarge = target != null && (target.$2 > width * 4 || target.$3 > height * 4);
    return [
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final o in ['2x', '3x', '4x', ..._boxes.keys, 'Custom'])
            ChoiceChip(label: Text(o), selected: size == o, onSelected: (_) => setState(() => size = o)),
        ],
      ),
      if (size == 'Custom') ...[
        const SizedBox(height: 10),
        Row(
          children: [
            for (final (c, label) in [(_w, 'Width'), (_h, 'Height')])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: TextField(
                    controller: c,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(5)],
                    decoration: InputDecoration(labelText: label),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ),
          ],
        ),
      ],
      if (!size.endsWith('x'))
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Keep the proportions'),
          subtitle: const Text('Off: the photo is stretched to the exact size.'),
          value: keepAspect,
          onChanged: (v) => setState(() => keepAspect = v),
        ),
      const SizedBox(height: 10),
      if (target != null) Text('Result: ${target.$2} × ${target.$3}'),
      if (tooLarge)
        Text(
          'This is more than 4x the photo. The largest size is ${width * 4} × ${height * 4}.',
          style: const TextStyle(color: warningColor),
        )
      else if (target != null && target.$2 * target.$3 > 3840 * 2160)
        const Text('Larger than 4K. This can take several minutes on this PC.', style: TextStyle(color: warningColor)),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: waiting || target == null || tooLarge ? null : () => _start('photo_upscale', target.$1),
        child: const Text('Upscale'),
      ),
      const SizedBox(height: 14),
      Text(
        'The AI adds details that may differ from the real scene. Check faces carefully, small ones above all.',
        style: muted,
      ),
    ];
  }
}

class _JobSummary extends StatelessWidget {
  const _JobSummary(this.job, this.state);
  final Json job;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final status = job['status'] as String;
    final id = job['id'] as int;
    final (label, action) = switch (status) {
      'done' => ('Show in folder', () => showInFolder(job['output_path'] as String)),
      'running' || 'queued' => ('Cancel', () => attempt(context, () => state.cancelJob(id))),
      'interrupted' => ('Resume', () => attempt(context, () => state.resumeJob(id))),
      _ => ('Try again', () => attempt(context, () => state.resumeJob(id))),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Wrap(spacing: 8, children: [Text(jobTitle(job)), StatusText(status)])),
              TextButton(onPressed: action, child: Text(label)),
            ],
          ),
          if (status == 'running') ...[
            LinearProgressIndicator(value: (job['progress'] as num).toDouble()),
            if (job['eta'] != null) Text('about ${shortTime(job['eta'] as num)} left'),
          ],
          if (job['error'] != null) SelectableText('${job['error']} ${(job['help'] as Json?)?['fix'] ?? ''}'),
        ],
      ),
    );
  }
}
