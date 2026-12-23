import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';

const _photos = XTypeGroup(label: 'Photos', extensions: ['jpg', 'jpeg', 'png', 'bmp', 'tif', 'tiff', 'webp']);

Future<void> pickPhoto(BuildContext context, AppState state) => attempt(context, () async {
  final file = await openFile(acceptedTypeGroups: [_photos]);
  if (file != null) await state.addPhoto(file.path);
  return null;
});

class UpscalePage extends StatefulWidget {
  const UpscalePage(this.state, {super.key});
  final AppState state;
  @override
  State<UpscalePage> createState() => _UpscalePageState();
}

class _UpscalePageState extends State<UpscalePage> {
  int scale = 4;

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final media = s.media;
    final choose = FilledButton.icon(
      onPressed: () => pickPhoto(context, s),
      icon: const Icon(Icons.add_photo_alternate_outlined),
      label: const Text('Choose photo'),
    );
    if (media == null) {
      return PageFrame(
        title: 'Photo Upscaling',
        scroll: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Make a small photo larger and sharper. Your original file is never changed.'),
              const SizedBox(height: 18),
              choose,
            ],
          ),
        ),
      );
    }
    final jobs = s.jobs.where((j) => j['media_id'] == media['id']).toList();
    final latest = jobs.firstOrNull;
    final done = latest?['status'] == 'done' ? latest : null;
    final w = (media['width'] as int) * scale, h = (media['height'] as int) * scale;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return PageFrame(
      title: 'Photo Upscaling',
      scroll: false,
      actions: [choose],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: done != null
                  ? CompareView(before: media['path'] as String, after: done['output_path'] as String)
                  : PhotoView(media['path'] as String),
            ),
          ),
          const SizedBox(width: 18),
          SizedBox(
            width: 310,
            child: ListView(
              children: [
                Text(fileName(media['path'] as String), style: Theme.of(context).textTheme.titleMedium),
                Text('${media['width']} × ${media['height']}  ·  ${s.project!['name']}', style: muted),
                const SizedBox(height: 20),
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 2, label: Text('2x')),
                    ButtonSegment(value: 3, label: Text('3x')),
                    ButtonSegment(value: 4, label: Text('4x')),
                  ],
                  selected: {scale},
                  onSelectionChanged: (v) => setState(() => scale = v.first),
                ),
                const SizedBox(height: 10),
                Text('Result: $w × $h'),
                if (w * h > 3840 * 2160)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      'Larger than 4K. This can take several minutes on this PC.',
                      style: TextStyle(color: Color(0xFFFFC46B)),
                    ),
                  ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: ['queued', 'running'].contains(latest?['status'])
                      ? null
                      : () => attempt(context, () => s.upscale(scale)),
                  child: const Text('Upscale'),
                ),
                const SizedBox(height: 16),
                Text(
                  'The AI adds details that may differ from the real scene. Check faces carefully, small ones above all.',
                  style: muted,
                ),
                const SizedBox(height: 20),
                for (final j in jobs.take(4)) _JobSummary(j, s),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _JobSummary extends StatelessWidget {
  const _JobSummary(this.job, this.state);
  final Json job;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final status = job['status'] as String;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('${job['params']['scale']}x  '),
              StatusText(status),
              const Spacer(),
              if (status == 'done')
                TextButton(
                  onPressed: () => showInFolder(job['output_path'] as String),
                  child: const Text('Show in folder'),
                )
              else if (status == 'running' || status == 'queued')
                TextButton(
                  onPressed: () => attempt(context, () => state.cancelJob(job['id'] as int)),
                  child: const Text('Cancel'),
                )
              else
                TextButton(
                  onPressed: () => attempt(context, () => state.resumeJob(job['id'] as int)),
                  child: Text(status == 'interrupted' ? 'Resume' : 'Try again'),
                ),
            ],
          ),
          if (status == 'running') ...[
            LinearProgressIndicator(value: (job['progress'] as num).toDouble()),
            if (job['eta'] != null) Text('about ${shortTime(job['eta'] as num)} left'),
          ],
          if (job['error'] != null) SelectableText('${job['error']}'),
        ],
      ),
    );
  }
}
