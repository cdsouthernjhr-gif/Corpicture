import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// Before and after of the same picture: one picture split by a line, or both side by side.
/// Scroll or pinch to zoom, drag with the right button or two fingers to move.
class CompareView extends StatefulWidget {
  const CompareView({super.key, required this.before, required this.after, this.preview, this.fullscreen = false});
  final String before, after;
  final Uint8List? preview; // shown instead of the file [after]
  final bool fullscreen;

  @override
  State<CompareView> createState() => _CompareViewState();
}

class _CompareViewState extends State<CompareView> {
  double split = 0.5, zoom = 1, _startZoom = 1;
  Offset shift = Offset.zero, _startFocal = Offset.zero;
  bool sideBySide = false;

  /// Zooms around a point, so that the detail under the pointer stays there.
  void _zoomTo(double value, Offset at, Size size) => setState(() {
    final next = value.clamp(1.0, 12.0);
    shift = at - (at - shift) * (next / zoom);
    zoom = next;
    _keepInside(size);
  });

  void _keepInside(Size size) =>
      shift = Offset(shift.dx.clamp(size.width * (1 - zoom), 0.0), shift.dy.clamp(size.height * (1 - zoom), 0.0));

  Widget _picture(String path, [Uint8List? bytes]) => Transform(
    transform: Matrix4.identity()
      ..translateByDouble(shift.dx, shift.dy, 0, 1)
      ..scaleByDouble(zoom, zoom, 1, 1),
    child: PhotoView(path, longest: zoom > 1.5 ? 5000 : 1800, bytes: bytes),
  );

  Widget _area(Widget Function(Size) child, {required bool line}) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest;
      void move(Offset p) => setState(() => split = (p.dx / size.width).clamp(0.0, 1.0));
      return Listener(
        onPointerSignal: (e) {
          if (e is PointerScrollEvent) _zoomTo(zoom * (e.scrollDelta.dy < 0 ? 1.2 : 1 / 1.2), e.localPosition, size);
        },
        onPointerMove: (e) {
          if (e.buttons == kSecondaryMouseButton) {
            setState(() {
              shift += e.localDelta;
              _keepInside(size);
            });
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: line ? (d) => move(d.localPosition) : null,
          onScaleStart: (d) {
            _startZoom = zoom;
            _startFocal = d.localFocalPoint;
          },
          onScaleUpdate: (d) {
            if (d.pointerCount < 2 && line) return move(d.localFocalPoint);
            setState(() {
              shift += d.localFocalPoint - _startFocal;
              _startFocal = d.localFocalPoint;
            });
            _zoomTo(_startZoom * d.scale, d.localFocalPoint, size);
          },
          child: ClipRect(child: child(size)),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (sideBySide)
        Row(
          children: [
            for (final (label, path, bytes) in [
              ('Before', widget.before, null),
              ('After', widget.after, widget.preview),
            ])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: _area(
                    (_) => Stack(
                      fit: StackFit.expand,
                      children: [
                        _picture(path, bytes),
                        Positioned(left: 10, top: 10, child: _Tag(label)),
                      ],
                    ),
                    line: false,
                  ),
                ),
              ),
          ],
        )
      else
        _area(
          (size) => Stack(
            fit: StackFit.expand,
            children: [
              _picture(widget.after, widget.preview),
              ClipRect(clipper: _Left(split), child: _picture(widget.before)),
              Positioned(
                key: const ValueKey('compare-line'),
                left: size.width * split - 1,
                top: 0,
                bottom: 0,
                child: Container(width: 2, color: Colors.white),
              ),
              const Positioned(left: 10, top: 10, child: _Tag('Before')),
              const Positioned(right: 10, top: 10, child: _Tag('After')),
            ],
          ),
          line: true,
        ),
      Positioned(
        right: 10,
        bottom: 10,
        child: Material(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (zoom > 1)
                TextButton(
                  onPressed: () => setState(() {
                    zoom = 1;
                    shift = Offset.zero;
                  }),
                  child: Text('${(zoom * 100).round()}%'),
                ),
              IconButton(
                tooltip: sideBySide ? 'One picture with a line' : 'Side by side',
                onPressed: () => setState(() {
                  sideBySide = !sideBySide;
                  zoom = 1;
                  shift = Offset.zero;
                }),
                icon: Icon(sideBySide ? Icons.compare_outlined : Icons.view_column_outlined, size: 20),
              ),
              IconButton(
                tooltip: widget.fullscreen ? 'Close full screen' : 'Full screen',
                onPressed: () => widget.fullscreen
                    ? Navigator.pop(context)
                    : Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          fullscreenDialog: true,
                          builder: (_) => Scaffold(
                            backgroundColor: Colors.black,
                            body: SafeArea(
                              child: CompareView(
                                before: widget.before,
                                after: widget.after,
                                preview: widget.preview,
                                fullscreen: true,
                              ),
                            ),
                          ),
                        ),
                      ),
                icon: Icon(widget.fullscreen ? Icons.fullscreen_exit : Icons.fullscreen, size: 20),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

class _Left extends CustomClipper<Rect> {
  _Left(this.split);
  final double split;
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * split, size.height);
  @override
  bool shouldReclip(_Left old) => old.split != split;
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(6)),
    child: Text(text),
  );
}

class PhotoView extends StatelessWidget {
  const PhotoView(this.path, {super.key, this.longest = 1800, this.bytes});
  final String path;
  final Uint8List? bytes; // a preview, shown instead of the file
  final int longest; // decoded at most this large, so a 4K result does not fill the memory

  @override
  Widget build(BuildContext context) => Image(
    image: bytes != null
        ? MemoryImage(bytes!)
        : ResizeImage(FileImage(File(path)), width: longest, height: longest, policy: ResizeImagePolicy.fit),
    fit: BoxFit.contain,
    gaplessPlayback: true,
    errorBuilder: (_, _, _) => const Center(child: Text('This file cannot be shown. It may have been moved.')),
  );
}
