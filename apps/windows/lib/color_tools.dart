import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'widgets.dart';

/// Common colors, by what they are used for. Mid-tones, because the photo keeps its own light.
const swatches = {
  'People': [
    ('Fair skin', '#dcac8c'),
    ('Light brown skin', '#c6936a'),
    ('Tan skin', '#b07a52'),
    ('Dark skin', '#80533a'),
    ('Lips', '#b8605c'),
    ('Black hair', '#2c2622'),
    ('Brown hair', '#5e4030'),
    ('Blond hair', '#c8a466'),
    ('Gray hair', '#a8a49e'),
  ],
  'Clothes': [
    ('Cream', '#e4d8bc'),
    ('Red', '#c03028'),
    ('Orange', '#d97a28'),
    ('Yellow', '#dcc04a'),
    ('Green', '#4c8a44'),
    ('Teal', '#2f8a88'),
    ('Light blue', '#8cb4d8'),
    ('Blue', '#3058b0'),
    ('Navy', '#2a3a68'),
    ('Purple', '#7a4c9c'),
    ('Pink', '#dc8aa8'),
    ('Khaki', '#a8946a'),
    ('Gray', '#808080'),
  ],
  'Surroundings': [
    ('Sky', '#7fb2dc'),
    ('Leaves', '#4e7438'),
    ('Dry grass', '#a89a58'),
    ('Earth', '#8a6244'),
    ('Light wood', '#b88a58'),
    ('Dark wood', '#6a4428'),
    ('Brick', '#a04c38'),
    ('Cream wall', '#d8ccac'),
    ('Green wall', '#a4bc9c'),
    ('Water', '#4c7c8c'),
  ],
};

/// How light a color looks, 0 to 100, like the L of Lab.
double lightness(String hex) {
  double part(int at) {
    final v = int.parse(hex.substring(at, at + 2), radix: 16) / 255;
    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4).toDouble();
  }

  final y = 0.2126 * part(1) + 0.7152 * part(3) + 0.0722 * part(5);
  return y <= 0.008856 ? 903.3 * y : 116 * pow(y, 1 / 3) - 16;
}

/// The colors of each use that are nearest to the light of a place in the photo: black hair is not blond.
List<(String, String)> fitting(double light) => [
  for (final group in swatches.values)
    ...([...group]..sort((a, b) => (lightness(a.$2) - light).abs().compareTo((lightness(b.$2) - light).abs()))).take(3),
];

/// Lets the user click on a color in another photo. Returns null when nothing was chosen.
Future<String?> pickFromPhoto(BuildContext context, XTypeGroup photos) async {
  final file = await openFile(acceptedTypeGroups: [photos]);
  if (file == null) return null;
  final codec = await ui.instantiateImageCodecFromBuffer(
    await ui.ImmutableBuffer.fromUint8List(await File(file.path).readAsBytes()),
    targetWidth: 1000,
  );
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  final pixels = (await image.toByteData())!;
  if (!context.mounted) return null;
  final size = Size(image.width.toDouble(), image.height.toDouble());
  final result = await showDialog<String>(context: context, builder: (context) => _PickDialog(file.path, size, pixels));
  image.dispose();
  return result;
}

/// The average of 7 x 7 pixels, so noise does not matter.
String colorAt(ByteData rgba, int width, int height, int x, int y) {
  final sum = [0, 0, 0];
  var n = 0;
  for (var j = max(0, y - 3); j <= min(height - 1, y + 3); j++) {
    for (var i = max(0, x - 3); i <= min(width - 1, x + 3); i++, n++) {
      for (var c = 0; c < 3; c++) {
        sum[c] += rgba.getUint8((j * width + i) * 4 + c);
      }
    }
  }
  return '#${[for (final v in sum) (v / n).round().toRadixString(16).padLeft(2, '0')].join()}';
}

class _PickDialog extends StatefulWidget {
  const _PickDialog(this.path, this.size, this.pixels);
  final String path;
  final Size size;
  final ByteData pixels;
  @override
  State<_PickDialog> createState() => _PickDialogState();
}

class _PickDialogState extends State<_PickDialog> {
  String? hex;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Click on a color'),
    content: SizedBox(
      width: 760,
      height: 480,
      child: Center(
        child: AspectRatio(
          aspectRatio: widget.size.aspectRatio,
          child: LayoutBuilder(
            builder: (context, box) => GestureDetector(
              onTapDown: (d) => setState(() {
                final p = d.localPosition / box.maxWidth * widget.size.width;
                hex = colorAt(
                  widget.pixels,
                  widget.size.width.toInt(),
                  widget.size.height.toInt(),
                  p.dx.round().clamp(0, widget.size.width.toInt() - 1),
                  p.dy.round().clamp(0, widget.size.height.toInt() - 1),
                );
              }),
              child: MouseRegion(cursor: SystemMouseCursors.precise, child: PhotoView(widget.path)),
            ),
          ),
        ),
      ),
    ),
    actions: [
      if (hex case final h?) ColorDot(h, size: 30),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(
        onPressed: hex == null ? null : () => Navigator.pop(context, hex),
        child: const Text('Use this color'),
      ),
    ],
  );
}

class ColorDot extends StatelessWidget {
  const ColorDot(this.hex, {super.key, this.size = 18, this.selected = false});
  final String hex;
  final double size;
  final bool selected;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: hexColor(hex),
      shape: BoxShape.circle,
      border: Border.all(color: selected ? Colors.white : Colors.white24, width: selected ? 3 : 1),
    ),
  );
}
