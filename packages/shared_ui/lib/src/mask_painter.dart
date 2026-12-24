import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_core/shared_core.dart';

import 'compare.dart';

/// One brush stroke in photo pixels. The backend draws the same strokes.
class Stroke {
  Stroke(this.width, this.erase, Offset start, {this.color}) : points = [start];
  final double width;
  final bool erase;
  String? color; // #rrggbb, only when recoloring
  final List<Offset> points;

  Json toJson() => {
    'points': [
      for (final p in points) ...[p.dx.roundToDouble(), p.dy.roundToDouble()],
    ],
    'width': width,
    'erase': erase,
    'color': ?color,
  };
}

Color hexColor(String hex) => Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));

/// Lets the user mark damage on a photo. The left button or one finger paints, the wheel
/// zooms, the right button moves the photo, and two fingers do both.
class MaskPainter extends StatefulWidget {
  const MaskPainter({
    super.key,
    required this.path,
    required this.size,
    required this.strokes,
    this.suggestion,
    this.color,
    required this.brush,
    required this.erase,
    required this.enabled,
    required this.onChanged,
    this.preview,
    this.previewed = 0,
  });
  final String path;
  final Size size; // of the photo, in pixels
  final List<Stroke> strokes;
  final Uint8List? suggestion;
  final String? color; // null paints damage in red
  final double brush;
  final bool erase, enabled;
  final VoidCallback onChanged;

  /// The photo as it will look after the first [previewed] strokes. Only newer strokes are drawn over it.
  final Uint8List? preview;
  final int previewed;

  @override
  State<MaskPainter> createState() => _MaskPainterState();
}

class _MaskPainterState extends State<MaskPainter> {
  double zoom = 1;
  Offset pan = Offset.zero; // of the photo's centre, in screen pixels
  Offset? cursor;
  Stroke? current;
  final _fingers = <int, Offset>{};
  ui.Image? suggestion;
  Object? _decoded;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(MaskPainter old) {
    super.didUpdateWidget(old);
    _decode();
  }

  @override
  void dispose() {
    suggestion?.dispose();
    super.dispose();
  }

  Future<void> _decode() async {
    final bytes = widget.suggestion;
    if (identical(bytes, _decoded)) return;
    _decoded = bytes;
    ui.Image? image;
    if (bytes != null) {
      final codec = await ui.instantiateImageCodec(bytes);
      image = (await codec.getNextFrame()).image;
      codec.dispose();
    }
    if (!mounted || !identical(bytes, _decoded)) {
      image?.dispose();
      return;
    }
    setState(() {
      suggestion?.dispose();
      suggestion = image;
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final view = box.biggest;
      final fit = (view.width / widget.size.width) < (view.height / widget.size.height)
          ? view.width / widget.size.width
          : view.height / widget.size.height;
      final scale = fit * zoom;
      final origin = view.center(Offset.zero) + pan - widget.size.center(Offset.zero) * scale;
      Offset toPhoto(Offset p) => (p - origin) / scale;

      void end() {
        if (current == null) return;
        current = null;
        widget.onChanged();
      }

      return MouseRegion(
        cursor: widget.enabled ? SystemMouseCursors.none : MouseCursor.defer,
        onHover: (e) => setState(() => cursor = e.localPosition),
        onExit: (_) => setState(() => cursor = null),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: (e) {
            if (e is! PointerScrollEvent) return;
            setState(() {
              final next = (zoom * (e.scrollDelta.dy < 0 ? 1.25 : 0.8)).clamp(1.0, 16.0);
              // Keep the point under the mouse in place.
              final fromCentre = e.localPosition - view.center(Offset.zero);
              pan = next == 1 ? Offset.zero : fromCentre - (fromCentre - pan) * (next / zoom);
              zoom = next;
            });
          },
          onPointerDown: (e) {
            if (e.kind == PointerDeviceKind.touch) {
              _fingers[e.pointer] = e.localPosition;
              if (_fingers.length == 2) {
                // The first finger was not meant to paint.
                setState(() {
                  if (widget.strokes.remove(current)) current = null;
                  cursor = null;
                });
              }
              if (_fingers.length > 1) return;
            }
            if (!widget.enabled || e.buttons != kPrimaryButton) return;
            setState(() {
              cursor = e.localPosition;
              current = Stroke(widget.brush, widget.erase, toPhoto(e.localPosition), color: widget.color);
              widget.strokes.add(current!);
            });
          },
          onPointerMove: (e) => setState(() {
            if (_fingers.containsKey(e.pointer)) {
              final old = _fingers[e.pointer]!;
              _fingers[e.pointer] = e.localPosition;
              if (_fingers.length == 1 && !widget.enabled) pan += e.localDelta;
              if (_fingers.length > 1) {
                final other = _fingers.entries.firstWhere((f) => f.key != e.pointer).value;
                final was = (old - other).distance, now = (e.localPosition - other).distance;
                final next = (zoom * (was < 1 ? 1 : now / was)).clamp(1.0, 16.0);
                final middle = (e.localPosition + other) / 2 - view.center(Offset.zero);
                pan = next == 1
                    ? Offset.zero
                    : middle - ((old + other) / 2 - view.center(Offset.zero) - pan) * (next / zoom);
                zoom = next;
              }
              if (_fingers.length > 1 || current == null) return;
            }
            cursor = e.localPosition;
            if (current != null) {
              final p = toPhoto(e.localPosition);
              // Skip tiny moves; the backend limits the points of one stroke.
              if ((p - current!.points.last).distance * scale >= 2 && current!.points.length < 9000) {
                current!.points.add(p);
              }
            } else if (e.buttons & (kSecondaryButton | kMiddleMouseButton) != 0) {
              pan += e.delta;
            }
          }),
          onPointerUp: (e) {
            if (_fingers.remove(e.pointer) != null) setState(() => cursor = null);
            end();
          },
          onPointerCancel: (e) {
            _fingers.remove(e.pointer);
            end();
          },
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fromRect(
                  rect: origin & (widget.size * scale),
                  child: PhotoView(widget.path, bytes: widget.preview),
                ),
                CustomPaint(
                  painter: _MarksPainter(
                    strokes: widget.preview == null ? widget.strokes : widget.strokes.skip(widget.previewed).toList(),
                    suggestion: suggestion,
                    size: widget.size,
                    origin: origin,
                    scale: scale,
                    cursor: widget.enabled ? cursor : null,
                    brush: widget.brush,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _MarksPainter extends CustomPainter {
  _MarksPainter({
    required this.strokes,
    required this.suggestion,
    required this.size,
    required this.origin,
    required this.scale,
    required this.cursor,
    required this.brush,
  });
  final List<Stroke> strokes;
  final ui.Image? suggestion;
  final Size size;
  final Offset origin;
  final double scale, brush;
  final Offset? cursor;

  @override
  void paint(Canvas canvas, Size view) {
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.scale(scale);
    canvas.clipRect(Offset.zero & size);
    // One half-transparent layer, so overlapping strokes look even and the eraser works.
    canvas.saveLayer(Offset.zero & size, Paint()..color = const Color(0x99FFFFFF));
    if (suggestion case final image?) {
      canvas.drawImageRect(
        image,
        Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.low,
      );
    }
    for (final s in strokes) {
      final paint = Paint()
        ..color = s.color == null ? const Color(0xFFFF2828) : hexColor(s.color!)
        ..blendMode = s.erase ? BlendMode.clear : BlendMode.srcOver
        ..strokeWidth = s.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      if (s.points.length == 1) {
        canvas.drawCircle(s.points.first, s.width / 2, paint..style = PaintingStyle.fill);
      } else {
        canvas.drawPath(Path()..addPolygon(s.points, false), paint);
      }
    }
    canvas.restore();
    canvas.restore();
    if (cursor case final c?) {
      final r = brush * scale / 2;
      canvas.drawCircle(
        c,
        r + 1,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke,
      );
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) => true; // strokes change in place
}
