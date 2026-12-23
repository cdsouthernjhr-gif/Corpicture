import 'package:material_ui/material_ui.dart';

const warningColor = Color(0xFFFFC46B);

const statusColors = {
  'done': Color(0xFF5BD6A0),
  'running': Color(0xFF6FB1FF),
  'queued': Color(0xFFB4BCCB),
  'interrupted': warningColor,
  'failed': Color(0xFFFF8A8A),
  'cancelled': Color(0xFF8E97A8),
  'PASS': Color(0xFF5BD6A0),
  'WARN': warningColor,
  'FAIL': Color(0xFFFF8A8A),
};

ThemeData restoreAiTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF3E8BFF),
    brightness: Brightness.dark,
    surface: const Color(0xFF14171D),
    surfaceContainerLow: const Color(0xFF1D2129),
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    cardTheme: const CardThemeData(elevation: 0, margin: EdgeInsets.zero),
  );
}

TextStyle mutedText(BuildContext c) => TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant);
