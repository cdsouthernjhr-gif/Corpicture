import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../color_tools.dart';
import '../widgets.dart';
import 'photo_page.dart';

/// Photos scanned from film negatives: even light, a lost color layer, and places the user knows the color of.
/// The engine makes the preview with the same code as the result.
class FilmPage extends StatefulWidget {
  const FilmPage(this.state, {super.key});
  final AppState state;
  @override
  State<FilmPage> createState() => _FilmPageState();
}

class _FilmPageState extends State<FilmPage> {
  static const _kinds = {'white': 'White', 'black': 'Black', 'skin': 'Skin', 'color': 'Another color'};
  static const _layers = {'auto': 'Find it', 'none': 'None is lost', 'blue': 'Blue', 'green': 'Green', 'red': 'Red'};

  Uint8List? picture;
  String? error;
  String? lost;
  bool aiReady = false, known = false; // known: the first answer has come
  String? kind; // what the next click marks
  String color = '#7a4c9c', group = 'Clothes';
  // How far a mark reaches, as a part of the longest side of the photo.
  final sizes = {'white': 0.3, 'black': 0.3, 'skin': 0.08, 'color': 0.15};
  bool showDust = false;
  int? seenJob; // the last finished job this page has shown
  bool saved = false;
  int _request = 0;
  Timer? _wait;

  AppState get s => widget.state;
  Json get now => s.filmFor(s.mediaId!);
  List<Json> get points => (now['points'] as List).cast<Json>();

  @override
  void initState() {
    super.initState();
    if (s.media != null) _load();
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  /// Asks for a new picture shortly after the last change; answers that come too late are not shown.
  void _load() {
    _wait?.cancel();
    final request = ++_request;
    _wait = Timer(const Duration(milliseconds: 80), () async {
      try {
        final r = await s.filmPreview(s.mediaId!, now, marks: showDust);
        if (mounted && request == _request) {
          setState(() {
            picture = base64Decode(r['jpeg'] as String);
            lost = r['lost'] as String?;
            aiReady = r['ai_ready'] == true;
            known = true;
            error = null;
          });
        }
      } catch (e) {
        if (mounted && request == _request) setState(() => error = '$e');
      }
    });
  }

  void _set(Json change) {
    setState(() {
      now.addAll(change);
      saved = false;
    });
    _load();
  }

  void _mark(double x, double y) {
    if (points.length >= 24) return;
    _set({
      'points': [
        ...points,
        {'x': x, 'y': y, 'kind': kind, 'color': kind == 'color' ? color : null, 'size': sizes[kind]},
      ],
    });
  }

  /// Sets the reach of the next marks of this kind, and of the last mark if it is one.
  void _reach(double v) {
    sizes[kind!] = (v * 100).round() / 100;
    final last = points.lastOrNull;
    if (last?['kind'] != kind) return setState(() {});
    _set({
      'points': [
        ...points.take(points.length - 1),
        {...last!, 'size': sizes[kind]},
      ],
    });
  }

  Widget _slider(String key, String label, String text, {double min = 0, double max = 1, bool enabled = true}) {
    final v = (now[key] as num).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label: $text'),
        Slider(
          value: v,
          min: min,
          max: max,
          divisions: ((max - min) * 20).round(),
          onChanged: enabled ? (x) => _set({key: (x * 100).round() / 100}) : null,
        ),
      ],
    );
  }

  String _percent(String key) => '${((now[key] as num) * 100).round()}%';

  Widget _view(String path, int width, int height) {
    if (picture == null) {
      return Center(child: error == null ? const CircularProgressIndicator() : SelectableText(error!));
    }
    if (kind == null) return CompareView(before: path, after: path, preview: picture);
    return Center(
      child: AspectRatio(
        aspectRatio: width / height,
        child: LayoutBuilder(
          builder: (context, box) => MouseRegion(
            cursor: SystemMouseCursors.precise,
            child: GestureDetector(
              key: const ValueKey('film-marks'),
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => _mark(
                (d.localPosition.dx / box.maxWidth).clamp(0.0, 1.0),
                (d.localPosition.dy / box.maxHeight).clamp(0.0, 1.0),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.memory(picture!, fit: BoxFit.fill, gaplessPlayback: true),
                  if (points.lastOrNull case final last? when last['kind'] == kind)
                    _circle(last, box, (last['size'] as num) * math.max(box.maxWidth, box.maxHeight)),
                  for (final (i, p) in points.indexed)
                    Positioned(
                      left: (p['x'] as num) * box.maxWidth - 11,
                      top: (p['y'] as num) * box.maxHeight - 11,
                      child: Tooltip(
                        message: '${_kinds[p['kind']]}. Click to remove.',
                        child: GestureDetector(
                          key: ValueKey('film-point-$i'),
                          onTap: () => _set({
                            'points': [...points]..removeAt(i),
                          }),
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: hexColor(_colorOf(p)),
                              border: Border.all(color: Colors.orange, width: 3),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// How far the last mark reaches.
  Widget _circle(Json p, BoxConstraints box, double r) => Positioned(
    left: (p['x'] as num) * box.maxWidth - r,
    top: (p['y'] as num) * box.maxHeight - r,
    width: 2 * r,
    height: 2 * r,
    child: IgnorePointer(
      child: DecoratedBox(
        key: const ValueKey('film-reach'),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Colors.orange.withValues(alpha: 0.6)),
        ),
      ),
    ),
  );

  static String _colorOf(Json p) => switch (p['kind']) {
    'white' => '#ffffff',
    'black' => '#000000',
    'skin' => '#c6936a',
    _ => p['color'] as String,
  };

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
        title: 'Film Negative',
        scroll: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('For photos scanned from film that turned yellow, blue or uneven.'),
              const SizedBox(height: 18),
              choose,
            ],
          ),
        ),
      );
    }
    final muted = mutedText(context);
    final jobs = s.jobs.where((j) => j['media_id'] == media['id'] && j['type'] == 'photo_film').toList();
    final waiting = ['queued', 'running'].contains(jobs.firstOrNull?['status']);
    final done = jobs.where((j) => j['status'] == 'done').firstOrNull;
    if (done != null && done['id'] != seenJob) {
      // The AI has looked at the film now, so the preview has its colors.
      seenJob = done['id'] as int;
      _load();
    }
    final model = s.modelById('ddcolor-tiny-fp16');
    final noModel = model != null && model['installed'] != true && !aiReady;
    final wantsAi = (now['ai'] as num) > 0 && !noModel;
    final path = media['path'] as String;

    return PageFrame(
      title: 'Film Negative',
      scroll: false,
      actions: [choose],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: _view(path, media['width'] as int, media['height'] as int),
            ),
          ),
          const SizedBox(width: 18),
          SizedBox(
            width: 330,
            child: ListView(
              children: [
                Text(fileName(path), style: Theme.of(context).textTheme.titleMedium),
                Text('${media['width']} × ${media['height']}', style: muted),
                const SizedBox(height: 12),
                if (error != null && picture != null) SelectableText(error!),
                if (known)
                  Text(switch ((now['layer'], lost)) {
                    ('auto', final String l) =>
                      'Found: the $l layer of this film holds no usable picture. It is rebuilt.',
                    ('auto', null) => 'All three color layers hold a picture.',
                    (_, final String l) => 'The $l layer is rebuilt.',
                    _ => 'No layer is rebuilt.',
                  }),
                const SizedBox(height: 14),
                if (noModel) ...[
                  Text('Colors by AI need the ${model['name']} model. It is downloaded once.'),
                  const SizedBox(height: 8),
                  ModelInstall(model: model, state: s),
                  const SizedBox(height: 14),
                ],
                FilledButton(
                  onPressed: waiting || !known
                      ? null
                      : () => attempt(context, () async {
                          await s.startJob('photo_film', {...now, if (noModel) 'ai': 0});
                          setState(() => saved = true);
                          return null;
                        }),
                  child: Text(wantsAi && !aiReady ? 'Restore colors with AI' : 'Save this version'),
                ),
                const SizedBox(height: 8),
                Text(
                  wantsAi && !aiReady
                      ? 'The AI has not looked at this film yet. After that, its colors follow the sliders too.'
                      : saved
                      ? 'Saved versions are listed below.'
                      : 'This is a preview. Save it to keep it.',
                  style: muted,
                ),
                const SizedBox(height: 18),
                const Text('What do you know about this photo?'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final e in _kinds.entries)
                      ChoiceChip(
                        label: Text(e.value),
                        selected: kind == e.key,
                        onSelected: (on) => setState(() => kind = on ? e.key : null),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  kind == null
                      ? 'Choose one, then click on places in the photo that had this color.'
                      : 'Click on such places in the photo. Click on a mark to remove it. '
                            'Choose "${_kinds[kind]}" again to compare with the scan.',
                  style: muted,
                ),
                if (kind == 'color') ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final name in swatches.keys)
                        ChoiceChip(
                          label: Text(name),
                          selected: group == name,
                          onSelected: (_) => setState(() => group = name),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (name, hex) in swatches[group]!)
                        Tooltip(
                          message: name,
                          child: InkWell(
                            key: ValueKey(hex),
                            customBorder: const CircleBorder(),
                            onTap: () => setState(() => color = hex),
                            child: ColorDot(hex, size: 32, selected: hex == color),
                          ),
                        ),
                    ],
                  ),
                ],
                if (kind != null) ...[
                  const SizedBox(height: 10),
                  Text('Reach of a mark: ${(sizes[kind]! * 100).round()}%'),
                  Slider(
                    key: const ValueKey('film-size'),
                    value: sizes[kind]!,
                    min: 0.02,
                    max: 0.6,
                    divisions: 58,
                    onChanged: _reach,
                  ),
                  Text('The circle shows the last mark. Make it smaller if other things change too.', style: muted),
                ],
                if (points.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => _set({'points': <Json>[]}),
                      child: Text('Remove all marks (${points.length})'),
                    ),
                  ),
                const SizedBox(height: 14),
                _slider('dust', 'Remove dust and hairs', _percent('dust')),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Show in red what is removed'),
                  value: showDust,
                  onChanged: (v) {
                    setState(() => showDust = v);
                    _load();
                  },
                ),
                _slider('lines', 'Remove straight lines', _percent('lines')),
                _slider('grain', 'Less grain', _percent('grain')),
                _slider('even', 'Even light', _percent('even')),
                _slider('ai', 'Colors by AI', _percent('ai'), enabled: !noModel),
                _slider('skin', 'Natural skin on faces', _percent('skin')),
                _slider('strength', 'Color strength', _percent('strength'), max: 2),
                _slider(
                  'warmth',
                  'Tone',
                  now['warmth'] == 0
                      ? 'neutral'
                      : '${_percent('warmth')} ${(now['warmth'] as num) > 0 ? '(warmer)' : '(cooler)'}',
                  min: -1,
                ),
                _slider('contrast', 'Contrast', _percent('contrast')),
                Row(
                  children: [
                    const Text('Lost layer:  '),
                    DropdownButton<String>(
                      value: now['layer'] as String,
                      items: [for (final e in _layers.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                      onChanged: (v) => _set({'layer': v}),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'A lost layer cannot be read again. Its colors are estimates, not the verified original colors.',
                  style: muted,
                ),
                const SizedBox(height: 18),
                if (done != null) ...[
                  OutlinedButton(
                    onPressed: () => attempt(context, () => s.addMedia(done['output_path'] as String)),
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
}
