import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'widgets.dart';

/// Shows the faces that were found. A click selects or skips one.
class FacePicker extends StatelessWidget {
  const FacePicker({
    super.key,
    required this.path,
    required this.size,
    required this.faces,
    required this.chosen,
    required this.onTap,
  });
  final String path;
  final Size size; // of the photo, in pixels
  final List<Json> faces;
  final Set<int> chosen;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final fitted = applyBoxFit(BoxFit.contain, size, box.biggest).destination;
      final origin = box.biggest.center(Offset.zero) - fitted.center(Offset.zero);
      final scale = fitted.width / size.width;
      return Stack(
        fit: StackFit.expand,
        children: [PhotoView(path), for (final (i, face) in faces.indexed) _face(context, i, face, origin, scale)],
      );
    },
  );

  Widget _face(BuildContext context, int i, Json face, Offset origin, double scale) {
    final [x, y, w, h] = (face['box'] as List).cast<num>();
    final area = Rect.fromLTWH(x * scale, y * scale, w * scale, h * scale).shift(origin);
    final selected = chosen.contains(i);
    return Positioned.fromRect(
      // Small faces stay easy to click.
      rect: Rect.fromCenter(
        center: area.center,
        width: area.width < 24 ? 24 : area.width,
        height: area.height < 24 ? 24 : area.height,
      ),
      child: Semantics(
        label: 'Face ${i + 1}',
        checked: selected,
        child: InkWell(
          key: ValueKey('face-$i'),
          onTap: () => onTap(i),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: selected ? Theme.of(context).colorScheme.primary : Colors.white60,
                width: selected ? 3 : 1.5,
              ),
            ),
            child: selected
                ? Align(
                    alignment: Alignment.topRight,
                    child: Icon(Icons.check_circle, size: 18, color: Theme.of(context).colorScheme.primary),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}
