import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'widgets.dart';

/// Plays one file. Tests use their own.
abstract class Sound {
  Future<void> open(String path);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Future<void> setVolume(double volume);
  Stream<Duration> get position;
  Stream<void> get ended;
  Future<void> dispose();
}

class FileSound implements Sound {
  final _player = ap.AudioPlayer();
  @override
  Future<void> open(String path) async {
    await _player.setReleaseMode(ap.ReleaseMode.stop);
    await _player.setSource(ap.DeviceFileSource(path));
  }

  @override
  Future<void> play() => _player.resume();
  @override
  Future<void> pause() => _player.pause();
  @override
  Future<void> seek(Duration to) => _player.seek(to);
  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);
  @override
  Stream<Duration> get position => _player.onPositionChanged;
  @override
  Stream<void> get ended => _player.onPlayerComplete;
  @override
  Future<void> dispose() => _player.dispose();
}

String clock(double seconds) {
  final s = seconds.floor(), h = s ~/ 3600, m = s % 3600 ~/ 60;
  final rest = '${s % 60}'.padLeft(2, '0');
  return h > 0 ? '$h:${'$m'.padLeft(2, '0')}:$rest' : '$m:$rest';
}

/// Waveforms with playback. With two files both run together and only one is heard,
/// so the user can switch at any moment and keep the same place.
class SoundCompare extends StatefulWidget {
  const SoundCompare({
    super.key,
    required this.create,
    required this.seconds,
    required this.before,
    required this.beforePeaks,
    this.after,
    this.afterPeaks = const [],
    this.start = 0,
    this.onPosition,
  });
  final Sound Function() create;
  final double seconds, start; // start: where a preview lies in the recording
  final String before;
  final String? after;
  final List<double> beforePeaks, afterPeaks;
  final ValueChanged<double>? onPosition;
  @override
  State<SoundCompare> createState() => _SoundCompareState();
}

class _SoundCompareState extends State<SoundCompare> {
  final sounds = <Sound>[];
  final _listening = <StreamSubscription<void>>[];
  bool ready = false, playing = false;
  late int heard = widget.after == null ? 0 : 1;
  double at = 0;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      for (final path in [widget.before, ?widget.after]) {
        final s = widget.create();
        sounds.add(s);
        await s.open(path).timeout(const Duration(seconds: 20));
        if (!mounted) return;
      }
      // The restored file leads; both have the same length.
      _listening
        ..add(
          sounds.last.position.listen((p) {
            if (mounted && playing) _at(p.inMilliseconds / 1000);
          }),
        )
        ..add(
          sounds.last.ended.listen((_) async {
            if (!mounted) return;
            setState(() => playing = false);
            await _all((s) => s.pause());
            await _seek(0);
          }),
        );
      await _volumes();
      if (mounted) setState(() => ready = true);
    } catch (e) {
      if (mounted) setState(() => error = 'This sound cannot be played here. The restored file is not affected. ($e)');
    }
  }

  @override
  void dispose() {
    for (final l in _listening) {
      unawaited(l.cancel());
    }
    for (final s in sounds) {
      unawaited(s.dispose().catchError((Object e) => debugPrint('sound: $e')));
    }
    super.dispose();
  }

  Future<void> _all(Future<void> Function(Sound) action) => Future.wait(sounds.map(action));
  Future<void> _volumes() async {
    for (final (i, s) in sounds.indexed) {
      await s.setVolume(sounds.length == 1 || i == heard ? 1 : 0);
    }
  }

  void _at(double seconds) {
    setState(() => at = seconds.clamp(0, widget.seconds));
    widget.onPosition?.call(widget.start + at);
  }

  Future<void> _seek(double seconds) async {
    _at(seconds);
    await _all((s) => s.seek(Duration(milliseconds: (at * 1000).round())));
  }

  Future<void> _toggle() async {
    setState(() => playing = !playing);
    if (playing) {
      await _all((s) => s.seek(Duration(milliseconds: (at * 1000).round())));
      await _all((s) => s.play());
    } else {
      await _all((s) => s.pause());
    }
  }

  void _hear(int i) {
    setState(() => heard = i);
    unawaited(_volumes());
  }

  Widget _wave(int i, String label, List<double> peaks) {
    final colors = Theme.of(context).colorScheme, on = widget.after == null || heard == i;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: on ? null : mutedText(context)),
          const SizedBox(height: 4),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => GestureDetector(
                key: ValueKey('wave-$i'),
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => unawaited(_seek(d.localPosition.dx / box.maxWidth * widget.seconds)),
                child: CustomPaint(
                  size: Size.infinite,
                  painter: WavePainter(
                    peaks,
                    at / widget.seconds,
                    on ? colors.primary : colors.onSurfaceVariant.withValues(alpha: 0.5),
                    colors.outlineVariant,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _wave(0, 'Original', widget.beforePeaks),
      if (widget.after != null) ...[const SizedBox(height: 12), _wave(1, 'Restored', widget.afterPeaks)],
      const SizedBox(height: 12),
      if (error != null)
        SelectableText(error!, style: const TextStyle(color: warningColor))
      else
        // On a phone the choice goes below the button.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 8,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton.filled(
                  tooltip: playing ? 'Pause' : 'Play',
                  onPressed: ready ? () => attempt(context, _toggle) : null,
                  icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                ),
                const SizedBox(width: 12),
                Text('${clock(widget.start + at)} / ${clock(widget.start + widget.seconds)}'),
              ],
            ),
            if (widget.after != null)
              SegmentedButton<int>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 0, label: Text('Original')),
                  ButtonSegment(value: 1, label: Text('Restored')),
                ],
                selected: {heard},
                onSelectionChanged: (v) => _hear(v.single),
              ),
          ],
        ),
    ],
  );
}

class WavePainter extends CustomPainter {
  WavePainter(this.peaks, this.at, this.color, this.rest);
  final List<double> peaks;
  final double at;
  final Color color, rest;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2, line = Paint()..strokeWidth = 1;
    if (peaks.isEmpty) {
      canvas.drawLine(Offset(0, mid), Offset(size.width, mid), line..color = rest);
      return;
    }
    // Quiet recordings are drawn taller, otherwise nothing could be seen.
    final top = math.max(0.05, peaks.reduce(math.max));
    final n = size.width.floor();
    for (var x = 0; x < n; x++) {
      final from = x * peaks.length ~/ n, to = math.max(from + 1, (x + 1) * peaks.length ~/ n);
      var p = 0.0;
      for (var i = from; i < to && i < peaks.length; i++) {
        p = math.max(p, peaks[i]);
      }
      final h = math.max(0.5, p / top * mid);
      line.color = x / n <= at ? color : color.withValues(alpha: color.a * 0.45);
      canvas.drawLine(Offset(x + 0.5, mid - h), Offset(x + 0.5, mid + h), line);
    }
    final x = at.clamp(0.0, 1.0) * size.width;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(WavePainter old) => old.at != at || old.peaks != peaks || old.color != color;
}
