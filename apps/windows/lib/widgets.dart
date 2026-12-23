import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';

import 'app_state.dart';

export 'package:shared_core/shared_core.dart';
export 'package:shared_ui/shared_ui.dart';

/// Asks before a model is downloaded. Nothing is downloaded without this.
Future<void> askInstall(BuildContext context, AppState state, Json model) async {
  final mb = ((model['file_size_bytes'] as num) / 1e6).round();
  final yes = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Download ${model['name']}?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$mb MB from ${Uri.parse(model['download_url'] as String).host}.'),
            const SizedBox(height: 8),
            Text('License: ${model['license']}'),
            const SizedBox(height: 8),
            const Text('After that it works without internet. Your photos are not sent.'),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text('Download $mb MB')),
      ],
    ),
  );
  if (yes == true && context.mounted) await attempt(context, () => state.installModel(model['id'] as String));
}

/// Download button, progress or error of one model.
class ModelInstall extends StatelessWidget {
  const ModelInstall({super.key, required this.model, required this.state});
  final Json model;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final progress = model['progress'] as num?;
    if (progress != null) {
      return Row(
        children: [
          Expanded(child: LinearProgressIndicator(value: progress.toDouble())),
          const SizedBox(width: 12),
          Text('${(progress * 100).round()}%'),
          TextButton(
            onPressed: () => attempt(context, () => state.pauseInstall(model['id'] as String)),
            child: const Text('Pause'),
          ),
          TextButton(
            onPressed: () => attempt(context, () => state.cancelInstall(model['id'] as String)),
            child: const Text('Cancel'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (model['install_error'] != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SelectableText('${model['install_error']}', style: TextStyle(color: statusColors['failed'])),
          ),
        if (model['partial'] == null)
          FilledButton(
            onPressed: () => askInstall(context, state, model),
            child: Text('Download ${((model['file_size_bytes'] as num) / 1e6).round()} MB'),
          )
        else
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                // The user already agreed to this download.
                onPressed: () => attempt(context, () => state.installModel(model['id'] as String)),
                child: Text('Continue download (${((model['partial'] as num) * 100).round()}% done)'),
              ),
              TextButton(
                onPressed: () => attempt(context, () => state.cancelInstall(model['id'] as String)),
                child: const Text('Discard'),
              ),
            ],
          ),
      ],
    );
  }
}

void showInFolder(String path) {
  if (Platform.isWindows) {
    Process.start('explorer.exe', ['/select,', path]);
  } else {
    Process.start('xdg-open', [File(path).parent.path]);
  }
}

class JobTile extends StatelessWidget {
  const JobTile({super.key, required this.job, required this.state, this.compact = false});
  final bool compact; // for narrow places: buttons below the text
  final Json job;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final status = job['status'] as String;
    final stats = job['stats'] as Json?;
    final id = job['id'] as int;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final details = [
      jobTitle(job),
      if (job['device_id'] != null) 'from a phone',
      if (job['provider'] != null) job['provider'] == 'CPUExecutionProvider' ? 'CPU' : 'Intel GPU (DirectML)',
      if (job['location'] != null && job['location'] != ProcessingLocation.localWindows.id)
        ProcessingLocation.byId(job['location'] as String)?.label ?? '${job['location']}',
      if (stats != null) '${shortTime(stats['seconds'] as num)}, peak ${stats['peak_ram_mb']} MB RAM',
      if (status == 'running') '${((job['progress'] as num) * 100).round()}%',
      if (status == 'running' && job['eta'] != null) 'about ${shortTime(job['eta'] as num)} left',
    ].join('  ·  ');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
        child: Flex(
          direction: compact ? Axis.vertical : Axis.horizontal,
          mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: compact ? CrossAxisAlignment.start : CrossAxisAlignment.center,
          children: [
            Flexible(
              flex: compact ? 0 : 1,
              fit: compact ? FlexFit.loose : FlexFit.tight,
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
                  for (final text in [
                    job['error'],
                    if (job['error'] != null) (job['help'] as Json?)?['fix'],
                    job['note'],
                  ])
                    if (text != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: SelectableText('$text', style: muted),
                      ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (status == 'done' && job['output_path'] != null)
              TextButton(
                onPressed: () => showInFolder(job['output_path'] as String),
                child: const Text('Show in folder'),
              ),
            if (['interrupted', 'failed', 'cancelled'].contains(status) && (job['help'] as Json?)?['retry'] != false)
              TextButton(
                onPressed: () => attempt(context, () => state.resumeJob(id)),
                child: Text(status == 'interrupted' ? 'Resume' : 'Try again'),
              ),
            if (status == 'running' && job['type'] == 'video_restore')
              TextButton(onPressed: () => attempt(context, () => state.pauseJob(id)), child: const Text('Pause')),
            if (['queued', 'running', 'interrupted'].contains(status))
              TextButton(onPressed: () => attempt(context, () => state.cancelJob(id)), child: const Text('Cancel')),
          ],
        ),
      ),
    );
  }
}
