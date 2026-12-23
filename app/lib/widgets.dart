import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';

const statusColors = {
  'done': Color(0xFF5BD6A0),
  'running': Color(0xFF6FB1FF),
  'queued': Color(0xFFB4BCCB),
  'interrupted': Color(0xFFFFC46B),
  'failed': Color(0xFFFF8A8A),
  'cancelled': Color(0xFF8E97A8),
  'PASS': Color(0xFF5BD6A0),
  'WARN': Color(0xFFFFC46B),
  'FAIL': Color(0xFFFF8A8A),
};

String fileName(String path) => path.split(RegExp(r'[\\/]')).last;

String shortTime(num seconds) => seconds < 90 ? '${seconds.round()} s' : '${(seconds / 60).round()} min';

/// Runs an action and shows its error or result at the bottom of the window.
Future<void> attempt(BuildContext context, Future<Object?> Function() action) async {
  final messenger = ScaffoldMessenger.of(context);
  void show(String text) => messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(text)));
  try {
    final result = await action();
    if (result is String) show(result);
  } catch (e) {
    show('$e');
  }
}

void showInFolder(String path) {
  if (Platform.isWindows) {
    Process.start('explorer.exe', ['/select,', path]);
  } else {
    Process.start('xdg-open', [File(path).parent.path]);
  }
}

class PageFrame extends StatelessWidget {
  const PageFrame({super.key, required this.title, this.actions = const [], required this.child, this.scroll = true});
  final String title;
  final List<Widget> actions;
  final Widget child;
  final bool scroll;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 22, 28, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.headlineSmall)),
            for (final a in actions) Padding(padding: const EdgeInsets.only(left: 8), child: a),
          ],
        ),
        const SizedBox(height: 18),
        Expanded(
          child: scroll
              ? SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 28),
                  child: SizedBox(width: double.infinity, child: child),
                )
              : Padding(padding: const EdgeInsets.only(bottom: 22), child: child),
        ),
      ],
    ),
  );
}

class Section extends StatelessWidget {
  const Section({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 14),
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );
}

class Fact extends StatelessWidget {
  const Fact(this.label, this.value, {super.key});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 170,
          child: Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );
}

class Meter extends StatelessWidget {
  const Meter({super.key, required this.label, required this.value, required this.percent});
  final String label;
  final String value;
  final num? percent;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 230,
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            Text(value, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: ((percent ?? 0) / 100).clamp(0, 1).toDouble()),
          ],
        ),
      ),
    ),
  );
}

class StatusText extends StatelessWidget {
  const StatusText(this.status, {super.key});
  final String status;

  @override
  Widget build(BuildContext context) => Text(
    status,
    style: TextStyle(color: statusColors[status], fontWeight: FontWeight.w600),
  );
}

class JobTile extends StatelessWidget {
  const JobTile({super.key, required this.job, required this.state});
  final Json job;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final status = job['status'] as String;
    final stats = job['stats'] as Json?;
    final id = job['id'] as int;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final details = [
      'Upscale ${job['params']['scale']}x',
      if (job['provider'] != null) job['provider'] == 'CPUExecutionProvider' ? 'CPU' : 'Intel GPU (DirectML)',
      if (stats != null) '${shortTime(stats['seconds'] as num)}, peak ${stats['peak_ram_mb']} MB RAM',
      if (status == 'running') '${((job['progress'] as num) * 100).round()}%',
      if (status == 'running' && job['eta'] != null) 'about ${shortTime(job['eta'] as num)} left',
    ].join('  ·  ');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(fileName(job['source_path'] as String), overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      StatusText(status),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Text(details, style: muted, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                  if (status == 'running') ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: (job['progress'] as num).toDouble()),
                  ],
                  for (final text in [job['error'], job['note']])
                    if (text != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: SelectableText('$text', style: muted),
                      ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (status == 'done')
              TextButton(
                onPressed: () => showInFolder(job['output_path'] as String),
                child: const Text('Show in folder'),
              ),
            if (['interrupted', 'failed', 'cancelled'].contains(status))
              TextButton(
                onPressed: () => attempt(context, () => state.resumeJob(id)),
                child: Text(status == 'interrupted' ? 'Resume' : 'Try again'),
              ),
            if (['queued', 'running', 'interrupted'].contains(status))
              TextButton(onPressed: () => attempt(context, () => state.cancelJob(id)), child: const Text('Cancel')),
          ],
        ),
      ),
    );
  }
}

/// Before and after of the same picture, split by a line the user can drag.
class CompareView extends StatefulWidget {
  const CompareView({super.key, required this.before, required this.after});
  final String before;
  final String after;

  @override
  State<CompareView> createState() => _CompareViewState();
}

class _CompareViewState extends State<CompareView> {
  double split = 0.5;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final x = box.maxWidth * split;
      void move(Offset p) => setState(() => split = (p.dx / box.maxWidth).clamp(0.0, 1.0));
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => move(d.localPosition),
        onTapDown: (d) => move(d.localPosition),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PhotoView(widget.after),
            ClipRect(clipper: _Left(split), child: PhotoView(widget.before)),
            Positioned(
              left: x - 1,
              top: 0,
              bottom: 0,
              child: Container(width: 2, color: Colors.white),
            ),
            const Positioned(left: 10, top: 10, child: _Tag('Before')),
            const Positioned(right: 10, top: 10, child: _Tag('After')),
          ],
        ),
      );
    },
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
  const PhotoView(this.path, {super.key});
  final String path;

  @override
  Widget build(BuildContext context) => Image(
    // Decoded at screen size, so a 4K result does not fill the memory.
    image: ResizeImage(FileImage(File(path)), width: 1800, height: 1800, policy: ResizeImagePolicy.fit),
    fit: BoxFit.contain,
    errorBuilder: (_, _, _) => const Center(child: Text('This file cannot be shown. It may have been moved.')),
  );
}
