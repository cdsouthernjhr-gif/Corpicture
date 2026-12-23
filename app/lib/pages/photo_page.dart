import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../mask_painter.dart';
import '../widgets.dart';

const _photos = XTypeGroup(label: 'Photos', extensions: ['jpg', 'jpeg', 'png', 'bmp', 'tif', 'tiff', 'webp']);

Future<void> pickPhoto(BuildContext context, AppState state) => attempt(context, () async {
  final file = await openFile(acceptedTypeGroups: [_photos]);
  if (file != null) await state.addPhoto(file.path);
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
  upscale('Photo Upscaling', 'Make a small photo larger and sharper. Your original file is never changed.');

  const PhotoTool(this.title, this.intro);
  final String title, intro;
}

/// One page for all photo tools: the photo on the left, the tool's options on the right.
class PhotoPage extends StatefulWidget {
  const PhotoPage(this.state, this.tool, {super.key});
  final AppState state;
  final PhotoTool tool;
  @override
  State<PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<PhotoPage> {
  int scale = 4;
  bool clean = false;
  double strength = 0.8, warmth = 0;
  double brush = 0;
  bool erase = false, marking = false, finding = false;

  AppState get s => widget.state;
  bool get repairing => widget.tool == PhotoTool.restore && !clean;

  bool _mine(Json j) => switch (widget.tool) {
    PhotoTool.restore => j['type'] == 'photo_repair' || (j['type'] == 'photo_upscale' && j['params']['scale'] == 1),
    PhotoTool.colorize => j['type'] == 'photo_colorize',
    PhotoTool.upscale => j['type'] == 'photo_upscale' && j['params']['scale'] != 1,
  };

  Future<void> _start(String type, Json params) async {
    await attempt(context, () => s.startJob(type, params));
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
      PhotoTool.colorize => s.modelById('ddcolor-tiny-fp16'),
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
                      marks: marks,
                      brush: brush,
                      erase: erase,
                      enabled: !waiting,
                      onChanged: s.marksChanged,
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
                if (model != null && model['installed'] != true) ...[
                  Text('This tool needs the ${model['name']} model. It is downloaded once.'),
                  const SizedBox(height: 12),
                  ModelInstall(model: model, state: s),
                ] else
                  ...switch (widget.tool) {
                    PhotoTool.restore when repairing => _repair(media, marks, waiting, showResult, muted),
                    PhotoTool.restore => _clean(waiting, muted),
                    PhotoTool.colorize => _colorize(waiting, muted),
                    PhotoTool.upscale => _upscale(width, height, waiting, muted),
                  },
                const SizedBox(height: 20),
                if (showResult) ...[
                  OutlinedButton(
                    onPressed: () => attempt(context, () => s.addPhoto(done['output_path'] as String)),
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
        title: const Text('Suggest light scratches'),
        subtitle: const Text('Can also mark real bright lines. Check it and erase mistakes.'),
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

  List<Widget> _colorize(bool waiting, TextStyle muted) => [
    Text('Color strength: ${(strength * 100).round()}%'),
    Slider(value: strength, max: 1.5, divisions: 15, onChanged: (v) => setState(() => strength = v)),
    Text(warmth == 0 ? 'Tone: neutral' : 'Tone: ${(warmth.abs() * 100).round()}% ${warmth > 0 ? 'warmer' : 'cooler'}'),
    Slider(value: warmth, min: -1, divisions: 10, onChanged: (v) => setState(() => warmth = v)),
    const SizedBox(height: 10),
    FilledButton(
      onPressed: waiting ? null : () => _start('photo_colorize', {'strength': strength, 'warmth': warmth}),
      child: const Text('Add color'),
    ),
    const SizedBox(height: 14),
    Text(
      'Colors are estimated by AI. They are not the verified original colors, and clothes are often wrong.',
      style: muted,
    ),
  ];

  List<Widget> _upscale(int width, int height, bool waiting, TextStyle muted) {
    final w = width * scale, h = height * scale;
    return [
      SegmentedButton<int>(
        segments: const [
          ButtonSegment(value: 2, label: Text('2x')),
          ButtonSegment(value: 3, label: Text('3x')),
          ButtonSegment(value: 4, label: Text('4x')),
        ],
        selected: {scale},
        onSelectionChanged: (v) => setState(() => scale = v.first),
      ),
      const SizedBox(height: 10),
      Text('Result: $w × $h'),
      if (w * h > 3840 * 2160)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            'Larger than 4K. This can take several minutes on this PC.',
            style: TextStyle(color: Color(0xFFFFC46B)),
          ),
        ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: waiting ? null : () => _start('photo_upscale', {'scale': scale}),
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
          if (job['error'] != null) SelectableText('${job['error']}'),
        ],
      ),
    );
  }
}
