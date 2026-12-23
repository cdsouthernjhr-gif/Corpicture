import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';

const _projectFiles = XTypeGroup(label: 'RestoreAI projects', extensions: ['json']);

enum _Order { newest, oldest, name }

class ProjectsPage extends StatefulWidget {
  const ProjectsPage(this.state, {super.key});
  final AppState state;
  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  String search = '', kind = 'all';
  _Order order = _Order.newest;

  AppState get state => widget.state;

  Future<void> _import() => attempt(context, () async {
    final file = await openFile(acceptedTypeGroups: [_projectFiles]);
    if (file == null) return null;
    try {
      await state.importProject(file.path);
    } on AppException catch (e) {
      if (e.code != 'PROJECT_CONFLICT' || !mounted) rethrow;
      final copy = await confirm(
        context,
        title: 'Import a copy?',
        text: '${e.message} The existing project is not changed. The file can be added as a second project.',
        action: 'Import a copy',
      );
      if (!copy) return null;
      await state.importProject(file.path, asCopy: true);
    }
    return 'Project imported';
  });

  Future<void> _action(String action, Json p) async {
    final id = p['id'] as int;
    switch (action) {
      case 'rename':
        final name = await askName(context, title: 'Rename project', initial: '${p['name']}');
        if (name != null && mounted) await attempt(context, () => state.renameProject(p, name));
      case 'duplicate':
        await attempt(context, () => state.duplicateProject(id));
      case 'export':
        await attempt(context, () async {
          final to = await getSaveLocation(suggestedName: 'project-$id.restoreai.json');
          if (to == null) return null;
          await state.exportProject(id, to.path);
          return 'Saved ${to.path}. Photos and videos are not part of this file.';
        });
      case 'delete':
        final yes = await confirm(
          context,
          title: 'Delete "${p['name']}"?',
          text: 'The project and its job list are removed. Your photos and results stay on disk.',
          action: 'Delete project',
        );
        if (yes && mounted) await attempt(context, () => state.deleteProject(id));
    }
  }

  Widget _media(Json m) {
    final missing = m['missing'] == true, kind = m['kind'], id = m['id'] as int;
    return ListTile(
      dense: true,
      leading: Icon(switch (kind) {
        'video' => Icons.movie_outlined,
        'audio' => Icons.graphic_eq_outlined,
        _ => Icons.photo_outlined,
      }),
      title: Text(fileName(m['path'] as String)),
      subtitle: missing
          ? const Text(
              'Not found on this PC. It was moved, or the project comes from another device.',
              style: TextStyle(color: warningColor),
            )
          : Text(
              '${m['width'] == null ? '' : '${m['width']} × ${m['height']}  ·  '}${fileSize(m['size_bytes'] as num)}',
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!missing)
            for (final place in Place.values.where((p) => p.section == Area.values.byName('$kind')))
              TextButton(
                onPressed: () => attempt(context, () async {
                  switch (kind) {
                    case 'video':
                      await state.selectVideo(id);
                    case 'audio':
                      unawaited(state.selectSound(id));
                    default:
                      state.selectMedia(id);
                  }
                  state.go(place);
                  return null;
                }),
                child: Text(place.label),
              ),
          IconButton(
            tooltip: 'Take out of the project',
            icon: const Icon(Icons.close, size: 18),
            onPressed: () async {
              final yes = await confirm(
                context,
                title: 'Take ${fileName(m['path'] as String)} out of the project?',
                text: 'The file itself stays on disk.',
                action: 'Take out',
              );
              if (yes && mounted) await attempt(context, () => state.removeMedia(id));
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = state.projects.where((p) => '${p['name']}'.toLowerCase().contains(search.toLowerCase())).toList();
    if (order == _Order.name) {
      shown.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    } else {
      final dir = order == _Order.newest ? -1 : 1;
      shown.sort((a, b) => dir * '${a['updated_at']}'.compareTo('${b['updated_at']}'));
    }
    return PageFrame(
      title: 'Projects',
      actions: [
        OutlinedButton(onPressed: _import, child: const Text('Import')),
        FilledButton.icon(
          onPressed: () async {
            final name = await askName(context, title: 'New project');
            if (name != null && context.mounted) await attempt(context, () => state.createProject(name));
          },
          icon: const Icon(Icons.add),
          label: const Text('New project'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search projects'),
                  onChanged: (v) => setState(() => search = v),
                ),
              ),
              const SizedBox(width: 16),
              DropdownButton<_Order>(
                value: order,
                items: const [
                  DropdownMenuItem(value: _Order.newest, child: Text('Newest first')),
                  DropdownMenuItem(value: _Order.oldest, child: Text('Oldest first')),
                  DropdownMenuItem(value: _Order.name, child: Text('By name')),
                ],
                onChanged: (v) => setState(() => order = v!),
              ),
              const SizedBox(width: 16),
              DropdownButton<String>(
                value: kind,
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('All files')),
                  DropdownMenuItem(value: 'photo', child: Text('Photos')),
                  DropdownMenuItem(value: 'video', child: Text('Videos')),
                  DropdownMenuItem(value: 'audio', child: Text('Audio')),
                ],
                onChanged: (v) => setState(() => kind = v!),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (state.projects.isEmpty)
            const Text('No projects yet. Choosing a photo creates one for you.')
          else if (shown.isEmpty)
            const Text('No project has this name.'),
          for (final p in shown)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Column(
                children: [
                  ListTile(
                    title: Text('${p['name']}'),
                    subtitle: Text(
                      'Files: ${p['media_count']}  ·  Jobs: ${p['job_count']}  ·  '
                      'Changed ${'${p['updated_at']}'.split('T').first}',
                    ),
                    selected: p['id'] == state.projectId,
                    onTap: () => attempt(context, () => state.openProject(p['id'] as int)),
                    trailing: PopupMenuButton<String>(
                      tooltip: 'Project actions',
                      onSelected: (v) => _action(v, p),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('Rename')),
                        PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
                        PopupMenuItem(value: 'export', child: Text('Export project file')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
                  ),
                  if (p['id'] == state.projectId)
                    for (final m in ((state.project?['media'] as List?) ?? []).cast<Json>())
                      if (kind == 'all' || m['kind'] == kind) _media(m),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
