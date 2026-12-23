import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';
import 'photo_page.dart';

/// Manual corrections with a live preview. The engine makes the preview with the same code as the result.
class PhotoEditorPage extends StatefulWidget {
  const PhotoEditorPage(this.state, {super.key});
  final AppState state;
  @override
  State<PhotoEditorPage> createState() => _PhotoEditorPageState();
}

class _PhotoEditorPageState extends State<PhotoEditorPage> {
  Uint8List? picture;
  String? error;
  Json? moving; // while a slider moves
  bool cropping = false, original = false;
  double? ratio;
  int _request = 0;
  Timer? _wait;

  AppState get s => widget.state;
  EditHistory get history => s.editsFor(s.mediaId!);
  Json get now => moving ?? history.now;

  /// Size after turning: crops are measured in it.
  Size get turned {
    final m = s.media!, w = (m['width'] as int).toDouble(), h = (m['height'] as int).toDouble();
    return (now['rotate'] as int) % 180 == 0 ? Size(w, h) : Size(h, w);
  }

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

  void _load() {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 150), () async {
      final request = ++_request;
      final params = original
          ? {...EditHistory.plain, 'rotate': now['rotate'], 'crop': cropping ? null : now['crop']}
          : {...now, if (cropping) 'crop': null};
      try {
        final r = await s.editPreview(s.mediaId!, params);
        if (mounted && request == _request) {
          setState(() {
            picture = base64Decode(r['jpeg'] as String);
            error = null;
          });
        }
      } catch (e) {
        if (mounted && request == _request) setState(() => error = '$e');
      }
    });
  }

  void _set(Json change, {bool finished = true}) {
    setState(() {
      moving = {...now, ...change};
      if (finished) {
        history.add(moving!);
        moving = null;
      }
    });
    _load();
  }

  void _turn(int degrees) {
    final size = turned;
    var crop = (now['crop'] as List?)?.cast<double>();
    if (crop != null) {
      final [x, y, w, h] = crop;
      crop = degrees == 90 ? [size.height - y - h, x, h, w] : [y, size.width - x - w, h, w];
    }
    _set({'rotate': ((now['rotate'] as int) + degrees) % 360, 'crop': crop});
  }

  Widget _slider(String key, String label, {double min = -1, double max = 1}) {
    final v = (now[key] as num).toDouble();
    return Row(
      children: [
        SizedBox(width: 96, child: Text(label)),
        Expanded(
          child: Slider(
            value: v,
            min: min,
            max: max,
            onChanged: (x) => _set({key: (x * 100).round() / 100}, finished: false),
            onChangeEnd: (x) => _set({key: (x * 100).round() / 100}),
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(key == 'exposure' ? v.toStringAsFixed(1) : '${(v * 100).round()}%', textAlign: TextAlign.end),
        ),
      ],
    );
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
        title: 'Photo Editor',
        scroll: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Correct light and color, crop and turn. Your original file is never changed.'),
              const SizedBox(height: 18),
              choose,
            ],
          ),
        ),
      );
    }
    final jobs = s.jobs.where((j) => j['media_id'] == media['id'] && j['type'] == 'photo_edit').toList();
    final waiting = ['queued', 'running'].contains(jobs.firstOrNull?['status']);
    final crop = (now['crop'] as List?)?.cast<double>();
    final size = crop == null ? turned : Size(crop[2], crop[3]);
    final view = picture == null
        ? Center(child: error == null ? const CircularProgressIndicator() : SelectableText(error!))
        : Image.memory(picture!, fit: BoxFit.contain, gaplessPlayback: true);

    return PageFrame(
      title: 'Photo Editor',
      scroll: false,
      actions: [
        IconButton(
          tooltip: 'Undo',
          onPressed: history.canUndo
              ? () {
                  setState(history.undo);
                  _load();
                }
              : null,
          icon: const Icon(Icons.undo),
        ),
        IconButton(
          tooltip: 'Redo',
          onPressed: history.canRedo
              ? () {
                  setState(history.redo);
                  _load();
                }
              : null,
          icon: const Icon(Icons.redo),
        ),
        choose,
      ],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: cropping
                  ? CropArea(
                      size: turned,
                      crop: crop == null ? Offset.zero & turned : Rect.fromLTWH(crop[0], crop[1], crop[2], crop[3]),
                      ratio: ratio,
                      onChanged: (r, finished) => setState(() {
                        // The picture itself does not change while cropping.
                        moving = {
                          ...now,
                          'crop': [r.left, r.top, r.width, r.height],
                        };
                        if (finished) {
                          history.add(moving!);
                          moving = null;
                        }
                      }),
                      child: view,
                    )
                  : InteractiveViewer(maxScale: 10, child: SizedBox.expand(child: view)),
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
                      Text(fileName(media['path'] as String), style: Theme.of(context).textTheme.titleMedium),
                      Text('Result: ${size.width.round()} × ${size.height.round()}', style: mutedText(context)),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 4,
                        children: [
                          IconButton(
                            tooltip: 'Turn left',
                            onPressed: () => _turn(270),
                            icon: const Icon(Icons.rotate_left),
                          ),
                          IconButton(
                            tooltip: 'Turn right',
                            onPressed: () => _turn(90),
                            icon: const Icon(Icons.rotate_right),
                          ),
                          FilterChip(
                            label: const Text('Crop'),
                            selected: cropping,
                            onSelected: (v) {
                              setState(() => cropping = v);
                              _load();
                            },
                          ),
                          FilterChip(
                            label: const Text('Show original'),
                            selected: original,
                            onSelected: (v) {
                              setState(() => original = v);
                              _load();
                            },
                          ),
                        ],
                      ),
                      if (cropping) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final (label, r) in [
                              ('Free', null),
                              ('Original', turned.aspectRatio),
                              ('1:1', 1.0),
                              ('4:3', 4 / 3),
                              ('3:2', 3 / 2),
                              ('16:9', 16 / 9),
                            ])
                              ChoiceChip(
                                label: Text(label),
                                selected: ratio == r,
                                onSelected: (_) {
                                  setState(() => ratio = r);
                                  if (r != null) {
                                    final w = math.min(turned.width, turned.height * r), h = w / r;
                                    _set({
                                      'crop': [(turned.width - w) / 2, (turned.height - h) / 2, w, h],
                                    });
                                  }
                                },
                              ),
                          ],
                        ),
                        TextButton(
                          onPressed: crop == null ? null : () => _set({'crop': null}),
                          child: const Text('Remove crop'),
                        ),
                      ],
                      const SizedBox(height: 12),
                      const Text('Light'),
                      _slider('exposure', 'Exposure', min: -3, max: 3),
                      _slider('brightness', 'Brightness'),
                      _slider('contrast', 'Contrast'),
                      const SizedBox(height: 8),
                      const Text('Color'),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('Automatic white balance'),
                        value: now['auto_white_balance'] as bool,
                        onChanged: (v) => _set({'auto_white_balance': v}),
                      ),
                      _slider('temperature', 'Warmth'),
                      _slider('tint', 'Green–pink'),
                      _slider('saturation', 'Saturation'),
                      const SizedBox(height: 8),
                      const Text('Detail'),
                      _slider('sharpness', 'Sharpness', min: 0),
                      _slider('denoise', 'Noise', min: 0),
                      const SizedBox(height: 12),
                      for (final j in jobs.take(3)) JobTile(job: j, state: s, compact: true),
                      if (jobs.firstOrNull?['status'] == 'done')
                        OutlinedButton(
                          onPressed: () => attempt(context, () => s.addMedia(jobs.first['output_path'] as String)),
                          child: const Text('Continue with this result'),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (history.changed)
                  TextButton(onPressed: () => _set(EditHistory.plain), child: const Text('Start over')),
                FilledButton(
                  onPressed: history.changed && !waiting
                      ? () => startWork(context, s, s.mediaId!, 'photo_edit', history.now, () async {
                          await s.startJob('photo_edit', history.now);
                          return null;
                        })
                      : null,
                  child: const Text('Save as a new photo'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A frame the user moves over the picture. All values are photo pixels.
class CropArea extends StatefulWidget {
  const CropArea({
    super.key,
    required this.size,
    required this.crop,
    required this.ratio,
    required this.onChanged,
    required this.child,
  });
  final Size size;
  final Rect crop;
  final double? ratio;
  final void Function(Rect crop, bool finished) onChanged;
  final Widget child;
  @override
  State<CropArea> createState() => _CropAreaState();
}

class _CropAreaState extends State<CropArea> {
  Offset? anchor, grab; // the fixed corner, or where the frame was grabbed
  Rect? start;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final view = box.biggest, size = widget.size;
      final scale = math.min(view.width / size.width, view.height / size.height);
      final origin = view.center(Offset.zero) - size.center(Offset.zero) * scale;
      Offset toPhoto(Offset p) => (p - origin) / scale;
      Offset inside(Offset p) => Offset(p.dx.clamp(0, size.width), p.dy.clamp(0, size.height));

      void drag(Offset at) {
        final p = toPhoto(at);
        if (grab != null) {
          final d = p - grab!, r = start!;
          widget.onChanged(
            Offset((r.left + d.dx).clamp(0, size.width - r.width), (r.top + d.dy).clamp(0, size.height - r.height)) &
                r.size,
            false,
          );
          return;
        }
        final a = anchor!, q = inside(p);
        var w = math.max((q.dx - a.dx).abs(), 16.0), h = math.max((q.dy - a.dy).abs(), 16.0);
        final left = q.dx < a.dx, up = q.dy < a.dy;
        final roomW = left ? a.dx : size.width - a.dx, roomH = up ? a.dy : size.height - a.dy;
        if (widget.ratio case final r?) {
          w = math.min(math.max(w, h * r), math.min(roomW, roomH * r));
          h = w / r;
        }
        w = math.min(w, roomW);
        h = math.min(h, roomH);
        widget.onChanged(Rect.fromLTWH(left ? a.dx - w : a.dx, up ? a.dy - h : a.dy, w, h), false);
      }

      return GestureDetector(
        key: const ValueKey('crop'),
        behavior: HitTestBehavior.opaque,
        onPanDown: (d) {
          final p = toPhoto(d.localPosition), r = widget.crop, near = 28 / scale;
          anchor = grab = null;
          for (final (corner, opposite) in [
            (r.topLeft, r.bottomRight),
            (r.topRight, r.bottomLeft),
            (r.bottomLeft, r.topRight),
            (r.bottomRight, r.topLeft),
          ]) {
            if ((p - corner).distance < near) {
              anchor = opposite;
              return;
            }
          }
          if (r.contains(p) && r.size != size) {
            grab = p;
            start = r;
          } else {
            anchor = inside(p);
          }
        },
        onPanUpdate: (d) => drag(d.localPosition),
        onPanEnd: (_) => widget.onChanged(widget.crop, true),
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            CustomPaint(
              painter: _CropPainter(
                Rect.fromPoints(widget.crop.topLeft * scale + origin, widget.crop.bottomRight * scale + origin),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.frame);
  final Rect frame;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(frame),
      Paint()..color = const Color(0x99000000),
    );
    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke;
    canvas.drawRect(frame, line);
    line.color = Colors.white38;
    for (final t in [1 / 3, 2 / 3]) {
      canvas
        ..drawLine(frame.topLeft + Offset(frame.width * t, 0), frame.bottomLeft + Offset(frame.width * t, 0), line)
        ..drawLine(frame.topLeft + Offset(0, frame.height * t), frame.topRight + Offset(0, frame.height * t), line);
    }
    for (final c in [frame.topLeft, frame.topRight, frame.bottomLeft, frame.bottomRight]) {
      canvas.drawCircle(c, 6, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.frame != frame;
}
