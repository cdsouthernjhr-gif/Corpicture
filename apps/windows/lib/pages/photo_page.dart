import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../color_tools.dart';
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
  // The settings of Vivid: old photos are mostly faded, and colors on them look faded too.
  double strength = 1.1, warmth = 0.05, saturation = 0.2, revive = 0.9, skin = 0.8;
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
  String color = swatches.values.first.first.$2;
  double tintStrength = 1;
  final picked = <String>[]; // taken from other photos

  // The colors while a slider moves or an area is painted, before anything is saved
  Timer? _wait;
  int _request = 0;
  Uint8List? preview;
  int previewed = 0; // strokes in [preview]
  int? shownJob; // the result the sliders belong to
  bool changed = false, needsRun = false;
  Json? hint; // about the last painted area
  Stroke? hinted;
  int? _photo; // the photo all of this is about
  String group = swatches.keys.first;

  List<(int, Uint8List)> versions = const []; // what the AI made of this photo
  int? version; // the chosen one; null is the first

  Json get _look => {
    'strength': strength,
    'saturation': saturation,
    'warmth': warmth,
    'revive': revive,
    'skin': skin,
    'version': version,
  };

  Future<void> _loadVersions(int id) async {
    try {
      final found = await s.colorVersions(id);
      if (mounted && s.mediaId == id) setState(() => versions = found);
    } catch (e) {
      debugPrint('versions: $e'); // the result itself can still be used
    }
  }

  /// Another photo was opened: nothing of the last one may stay.
  void _newPhoto() {
    _forget();
    shownJob = null;
    versions = const [];
    version = null;
    _photo = s.mediaId;
    if (tinting && s.marksFor(s.mediaId!).colorStrokes.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && s.mediaId != null) _painted();
      });
    }
  }

  void _forget() {
    _wait?.cancel();
    _request++;
    preview = null;
    previewed = 0;
    changed = needsRun = false;
    hint = hinted = null;
  }

  /// Asks for a new picture shortly after the last change; answers that come too late are not shown.
  void _show(Future<Uint8List> Function() ask, {int strokes = 0}) {
    _wait?.cancel();
    final request = ++_request;
    _wait = Timer(const Duration(milliseconds: 60), () async {
      try {
        final picture = await ask();
        if (mounted && request == _request) {
          setState(() {
            preview = picture;
            previewed = strokes;
            needsRun = false;
          });
        }
      } catch (e) {
        debugPrint('preview: $e');
        if (mounted && request == _request) {
          setState(() {
            preview = null;
            needsRun = true;
          });
        }
      }
    });
  }

  void _setLook({double? strength, double? saturation, double? warmth, double? revive, double? skin}) {
    setState(() {
      this.strength = strength ?? this.strength;
      this.saturation = saturation ?? this.saturation;
      this.warmth = warmth ?? this.warmth;
      this.revive = revive ?? this.revive;
      this.skin = skin ?? this.skin;
      changed = true;
    });
    final id = s.mediaId!;
    if (shownJob != null) _show(() => s.colorPreview(id, _look));
  }

  void _painted() {
    final strokes = s.marksFor(s.mediaId!).colorStrokes, id = s.mediaId!;
    s.marksChanged();
    if (strokes.every((x) => x.erase)) {
      setState(_forget);
      return;
    }
    final params = {
      'strength': tintStrength,
      'strokes': [for (final x in strokes) x.toJson()],
    };
    _show(() => s.tintPreview(id, params), strokes: strokes.length);
    final last = strokes.last;
    if (last.erase || identical(last, hinted)) return;
    hinted = last;
    unawaited(() async {
      try {
        final answer = await s.suggestColor(id, last);
        if (mounted && identical(last, hinted)) setState(() => hint = answer);
      } catch (e) {
        debugPrint('color: $e'); // only a hint
      }
    }());
  }

  /// Gives the last painted area another color.
  void _recolorLast(String hex) {
    final last = s.marksFor(s.mediaId!).colorStrokes.lastWhere((x) => !x.erase);
    setState(() {
      last.color = hex;
      color = hex;
      erase = false;
    });
    _painted();
  }

  @override
  void dispose() {
    _wait?.cancel();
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
    if (_photo != s.mediaId) _newPhoto();
    final width = media['width'] as int, height = media['height'] as int;
    if (brush == 0) brush = ((width > height ? width : height) / 60).clamp(4, 400).toDouble();
    final path = media['path'] as String;
    final jobs = s.jobs.where((j) => j['media_id'] == media['id'] && _mine(j)).toList();
    final latest = jobs.firstOrNull;
    final done = latest?['status'] == 'done' ? latest : null;
    final waiting = ['queued', 'running'].contains(latest?['status']);
    final marks = s.marksFor(media['id'] as int);
    final showResult = done != null && !marking;
    if (widget.tool == PhotoTool.colorize && !tinting && done != null && done['id'] != shownJob) {
      // The sliders start where the result was made.
      final p = done['params'] as Json;
      double value(String key, double other) => ((p[key] ?? other) as num).toDouble();
      _forget();
      shownJob = done['id'] as int;
      strength = value('strength', 0.8);
      saturation = value('saturation', 0);
      warmth = value('warmth', 0);
      revive = value('revive', 0);
      skin = value('skin', 0);
      version = p['version'] as int?;
      unawaited(_loadVersions(s.mediaId!));
    }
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
                  ? CompareView(before: path, after: done['output_path'] as String, preview: tinting ? null : preview)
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
                      onChanged: _painted,
                      preview: preview,
                      previewed: previewed,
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
                      _forget();
                      shownJob = null;
                      s.recolor = v.first;
                      s.marksChanged();
                      if (tinting && marks.colorStrokes.isNotEmpty) _painted();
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
                    PhotoTool.colorize => _colorize(waiting, showResult, muted),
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
                      onPressed: changed
                          ? null
                          : () {
                              s.recolor = true;
                              attempt(context, () => s.addMedia(done['output_path'] as String));
                            },
                      child: const Text('Correct colors by hand'),
                    ),
                    const SizedBox(height: 8),
                  ],
                  OutlinedButton(
                    onPressed: changed ? null : () => attempt(context, () => s.addMedia(done['output_path'] as String)),
                    child: const Text('Continue with this result'),
                  ),
                  const SizedBox(height: 12),
                ],
                for (final j in jobs.take(4)) JobSummary(j, s),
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
      Text('Paint over an area. The photo shows the color at once; light and shadow stay the same.', style: muted),
      const SizedBox(height: 14),
      if (hint != null && strokes.any((x) => !x.erase)) ...[
        const Text('Try on the last painted area'),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (name, hex) in [
              if (hint!['color'] case final String ai) ("AI's estimate", ai),
              ...fitting((hint!['light'] as num).toDouble()),
            ])
              ActionChip(avatar: ColorDot(hex), label: Text(name), onPressed: () => _recolorLast(hex)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Chosen to match how light that place is. Nobody can read the true color from a gray photo.',
          style: muted,
        ),
        const SizedBox(height: 14),
      ],
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final name in [...swatches.keys, if (picked.isNotEmpty) _fromPhotos])
            ChoiceChip(label: Text(name), selected: group == name, onSelected: (_) => setState(() => group = name)),
        ],
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (name, hex) in swatches[group] ?? [for (final h in picked) (h, h)])
            Tooltip(
              message: name,
              child: InkWell(
                key: ValueKey(hex),
                customBorder: const CircleBorder(),
                onTap: () => setState(() {
                  color = hex;
                  erase = false;
                }),
                child: ColorDot(hex, size: 32, selected: hex == color && !erase),
              ),
            ),
        ],
      ),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: () => attempt(context, () async {
          final hex = await pickFromPhoto(context, _photos);
          if (hex != null && mounted) {
            setState(() {
              if (!picked.contains(hex)) picked.add(hex);
              group = _fromPhotos;
              color = hex;
              erase = false;
            });
          }
          return null;
        }),
        icon: const Icon(Icons.colorize_outlined),
        label: const Text('Take a color from another photo'),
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
      Slider(
        value: tintStrength,
        min: 0.1,
        divisions: 9,
        onChanged: (v) {
          setState(() => tintStrength = v);
          if (preview != null) _painted();
        },
      ),
      Row(
        children: [
          TextButton(
            onPressed: strokes.isEmpty || waiting
                ? null
                : () {
                    strokes.removeLast();
                    _painted();
                  },
            child: const Text('Undo'),
          ),
          TextButton(
            onPressed: strokes.isEmpty || waiting
                ? null
                : () {
                    strokes.clear();
                    _painted();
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
        child: const Text('Save this version'),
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

  static const _fromPhotos = 'Your photos';
  static const _looks = {
    // strength, saturation, warmth, revive, skin
    'Vivid': (1.1, 0.2, 0.05, 0.9, 0.8),
    'Natural': (0.95, 0.0, 0.0, 0.6, 0.7),
    'Soft': (0.55, -0.1, 0.1, 0.3, 0.5),
  };

  List<Widget> _colorize(bool waiting, bool showResult, TextStyle muted) {
    final look =
        _looks.entries.where((e) => e.value == (strength, saturation, warmth, revive, skin)).firstOrNull?.key ??
        'Custom';
    return [
      if (showResult && versions.length > 1) ...[
        const Text('The AI made these colors. Click the best one.'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (i, picture) in versions)
              InkWell(
                key: ValueKey('version-$i'),
                onTap: () {
                  version = i;
                  _setLook();
                },
                child: Container(
                  width: 148,
                  height: 104,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: i == (version ?? versions.first.$1)
                          ? Theme.of(context).colorScheme.primary
                          : Colors.white24,
                      width: i == (version ?? versions.first.$1) ? 3 : 1,
                    ),
                  ),
                  child: Image.memory(picture, fit: BoxFit.cover, gaplessPlayback: true),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
      ],
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final e in _looks.entries)
            ChoiceChip(
              label: Text(e.key),
              selected: look == e.key,
              onSelected: (_) => _setLook(
                strength: e.value.$1,
                saturation: e.value.$2,
                warmth: e.value.$3,
                revive: e.value.$4,
                skin: e.value.$5,
              ),
            ),
          ChoiceChip(label: const Text('Custom'), selected: look == 'Custom', onSelected: null),
        ],
      ),
      const SizedBox(height: 14),
      Text('Revive faded photo: ${(revive * 100).round()}%'),
      Slider(
        value: revive,
        divisions: 20,
        onChanged: (v) => _setLook(revive: (v * 100).round() / 100),
      ),
      Text('Natural skin on faces: ${(skin * 100).round()}%'),
      Slider(
        value: skin,
        divisions: 20,
        onChanged: (v) => _setLook(skin: (v * 100).round() / 100),
      ),
      Text('Intensity: ${(strength * 100).round()}%'),
      Slider(
        value: strength,
        max: 1.5,
        divisions: 30,
        onChanged: (v) => _setLook(strength: (v * 100).round() / 100),
      ),
      Text('Saturation: ${(saturation * 100).round()}%'),
      Slider(
        value: saturation,
        min: -1,
        divisions: 20,
        onChanged: (v) => _setLook(saturation: (v * 100).round() / 100),
      ),
      Text(
        warmth == 0 ? 'Tone: neutral' : 'Tone: ${(warmth.abs() * 100).round()}% ${warmth > 0 ? 'warmer' : 'cooler'}',
      ),
      Slider(
        value: warmth,
        min: -1,
        divisions: 20,
        onChanged: (v) => _setLook(warmth: (v * 100).round() / 100),
      ),
      const SizedBox(height: 10),
      FilledButton(
        onPressed: waiting || (showResult && !changed) ? null : () => _start('photo_colorize', _look),
        child: Text(showResult && !needsRun ? 'Save this version' : 'Add color'),
      ),
      const SizedBox(height: 8),
      Text(switch ((showResult, changed, needsRun)) {
        (false, _, _) => 'After the first time, the photo follows the sliders.',
        (_, true, true) => 'Add color once more. After that, the photo follows the sliders.',
        (_, true, false) => 'This is a preview. Save it to keep it.',
        _ => 'Saved. Move a slider and the photo follows.',
      }),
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

class JobSummary extends StatelessWidget {
  const JobSummary(this.job, this.state, {super.key});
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
