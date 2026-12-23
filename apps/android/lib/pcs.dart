import 'package:material_ui/material_ui.dart';
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';

import 'app_state.dart';
import 'restore.dart';

/// Connects to what a QR code names, a PC or a cloud server, after the user has read what that means.
Future<void> scanCode(BuildContext context, AppState state) => attempt(context, () async {
  final link = await state.device.scan();
  if (link == null || !context.mounted) return null;
  final pc = await state.device.pairBegin(link: link);
  if (!context.mounted || !await _agree(context, state, pc)) return null;
  await state.pair();
  return AppState.isCloud(pc) ? 'Connected to ${pc['name']}' : 'Paired with ${pc['name']}';
});

Future<bool> _agree(BuildContext context, AppState state, Json pc) {
  if (!AppState.isCloud(pc)) {
    return confirm(
      context,
      title: 'Pair with "${pc['name']}"?',
      text:
          'Check that this is the name on the screen of your PC. '
          'Only the photos, videos and sounds you choose are sent there, encrypted, inside your own network.',
      action: 'Pair',
    );
  }
  if (state.cloud != null && state.cloud!['id'] != pc['id']) {
    throw AppException('Disconnect ${state.cloud!['name']} first.', code: 'BUSY');
  }
  return confirm(
    context,
    title: 'Connect to "${pc['name']}"?',
    text:
        'This is a server in the internet, not a PC in your home. Connecting sends nothing. The app asks before each file '
        'that would go there.',
    action: 'Connect',
  );
}

/// Pairing with Windows PCs, and the PCs that are paired.
class PcSection extends StatelessWidget {
  const PcSection(this.state, {super.key});
  final AppState state;

  Future<void> _typeCode(BuildContext context, String host, int port) async {
    final pc = await state.device.pairBegin(host: host, port: port);
    if (!context.mounted) return;
    if (AppState.isCloud(pc)) {
      throw AppException('This is a cloud server. Connect to it under Cloud.', code: 'INVALID_INPUT');
    }
    final code = await askName(
      context,
      title: 'Pair with "${pc['name']}"?',
      label: 'Code on the screen of the PC',
      action: 'Pair',
    );
    if (code == null) return;
    await state.pair(code: code);
  }

  Future<void> _find(BuildContext context) => attempt(context, () async {
    final found = await showDialog<Json>(context: context, builder: (_) => _FindDialog(state));
    if (found == null || !context.mounted) return null;
    var host = found['host'] as String?, port = found['port'] as int? ?? bridgePort;
    if (host == null) {
      final typed = await askName(
        context,
        title: 'Address of the PC',
        label: 'For example 192.168.1.20',
        action: 'Next',
      );
      if (typed == null || !context.mounted) return null;
      final parts = typed.trim().split(':');
      host = parts.first;
      port = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : bridgePort;
      if (!RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host) || port < 1 || port > 65535) {
        throw AppException('Type the address that the PC shows, for example 192.168.1.20.', code: 'INVALID_INPUT');
      }
    }
    await _typeCode(context, host, port);
    return null;
  });

  @override
  Widget build(BuildContext context) => Section(
    title: 'Windows PC',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (state.windowsPcs.isEmpty)
          const Text(
            'Let your own PC do the heavy work, also faces and videos. On the PC, open Device Bridge in RestoreAI Studio, '
            'switch it on and choose "Pair a phone". Both must be in the same Wi-Fi.',
          ),
        for (final pc in state.windowsPcs) _pc(context, pc),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => scanCode(context, state),
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan the QR code'),
            ),
            OutlinedButton(onPressed: () => _find(context), child: const Text('Use a code instead')),
          ],
        ),
      ],
    ),
  );

  Widget _pc(BuildContext context, Json pc) {
    final about = state.pcAbout[pc['id']];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.desktop_windows_outlined),
      title: Text('${pc['name']}'),
      subtitle: Text(switch (about) {
        null => 'Checking the connection…',
        {'error': final e} => '$e',
        _ => 'Connected, ${fileSize(about['free_bytes'] as num)} free',
      }, style: about?['error'] != null ? const TextStyle(color: warningColor) : mutedText(context)),
      trailing: PopupMenuButton<String>(
        tooltip: 'Actions for this PC',
        onSelected: (v) async {
          if (v == 'check') return attempt(context, () => state.askPc(pc['id'] as String));
          final yes = await confirm(
            context,
            title: 'Remove ${pc['name']}?',
            text: 'Unfinished work on that PC stops. Results on this phone stay. You can pair again at any time.',
            action: 'Remove',
          );
          if (yes && context.mounted) await attempt(context, () => state.removePc(pc));
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'check', child: Text('Check the connection')),
          PopupMenuItem(value: 'remove', child: Text('Remove')),
        ],
      ),
    );
  }
}

/// The connection to a cloud server. Without one, nothing is ever sent to the internet.
class CloudSection extends StatelessWidget {
  const CloudSection(this.state, {super.key});
  final AppState state;

  Future<void> _connect(BuildContext context) => attempt(context, () async {
    final typed = await askName(
      context,
      title: 'Address of the server',
      label: 'For example 203.0.113.7',
      action: 'Next',
    );
    if (typed == null || !context.mounted) return null;
    final found = RegExp(r'^([A-Za-z0-9.-]{1,253})(?::(\d{1,5}))?$').firstMatch(typed.trim());
    final port = int.parse(found?[2] ?? '$bridgePort');
    if (found == null || port < 1 || port > 65535) {
      throw AppException('Type the address that the server shows, for example 203.0.113.7.', code: 'INVALID_INPUT');
    }
    final Json server;
    try {
      server = await state.device.pairBegin(host: found[1], port: port);
    } on AppException catch (e) {
      if (e.code != 'PC_UNREACHABLE') rethrow;
      throw AppException(
        'The cloud server does not answer. Check the address and that its port is open.',
        code: e.code,
      );
    }
    if (!AppState.isCloud(server)) throw AppException('This is a PC. Pair it under Windows PC.', code: 'INVALID_INPUT');
    if (!context.mounted || !await _agree(context, state, server) || !context.mounted) return null;
    final code = await askName(context, title: 'Code', label: 'Code that the server shows', action: 'Connect');
    if (code == null) return null;
    await state.pair(code: code);
    return 'Connected to ${server['name']}';
  });

  @override
  Widget build(BuildContext context) {
    final cloud = state.cloud, about = state.pcAbout[cloud?['id']];
    return Section(
      title: 'Cloud',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: cloud == null
            ? [
                const Text(
                  'Not connected. Your files are never sent to the internet. This app has no cloud of its own; with your own '
                  'server it can do work that is too much for your devices.',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(onPressed: () => _connect(context), child: const Text('Connect a server')),
                    TextButton(onPressed: () => scanCode(context, state), child: const Text('Scan its QR code')),
                  ],
                ),
              ]
            : [
                Text('${cloud['name']} (${cloud['host']})', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 6),
                if (about?['error'] != null)
                  Text('${about!['error']}', style: const TextStyle(color: warningColor))
                else if (about?['cloud'] == null)
                  Text('Checking the connection…', style: mutedText(context))
                else
                  CloudFacts({...about!['cloud'] as Json, 'functions': about['functions']}),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => attempt(context, () => state.askPc(cloud['id'] as String)),
                      child: const Text('Check'),
                    ),
                    TextButton(
                      onPressed: () async {
                        final yes = await confirm(
                          context,
                          title: 'Delete everything there?',
                          text:
                              'Unfinished work in the cloud stops. Its files, results and the list of work are deleted from '
                              'the server. Results on this phone stay.',
                          action: 'Delete',
                        );
                        if (yes && context.mounted) await attempt(context, state.deleteCloudData);
                      },
                      child: const Text('Delete data there'),
                    ),
                    TextButton(
                      onPressed: () async {
                        final yes = await confirm(
                          context,
                          title: 'Disconnect ${cloud['name']}?',
                          text:
                              'Everything of this phone is deleted from the server, and unfinished work there stops. '
                              'Results on this phone stay. To connect again you need a new code.',
                          action: 'Disconnect',
                        );
                        if (yes && context.mounted) await attempt(context, () => state.removePc(cloud));
                      },
                      child: const Text('Disconnect'),
                    ),
                  ],
                ),
              ],
      ),
    );
  }
}

class _FindDialog extends StatefulWidget {
  const _FindDialog(this.state);
  final AppState state;
  @override
  State<_FindDialog> createState() => _FindDialogState();
}

class _FindDialogState extends State<_FindDialog> {
  late Future<List<Json>> found = widget.state.device.searchPcs();

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Choose the PC'),
    content: FutureBuilder(
      future: found,
      builder: (context, r) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (r.connectionState != ConnectionState.done)
            const LinearProgressIndicator()
          else if (r.data?.isNotEmpty != true)
            const Text(
              'No PC answered. Check that the Device Bridge is switched on, that both use the same Wi-Fi, and that '
              'Windows allows RestoreAI Studio in private networks. Some routers keep devices apart; then type the address.',
            )
          else
            for (final pc in r.data!)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.desktop_windows_outlined),
                title: Text('${pc['name']}'),
                subtitle: Text('${pc['host']}'),
                onTap: () => Navigator.pop(context, pc),
              ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => setState(() => found = widget.state.device.searchPcs()),
        child: const Text('Search again'),
      ),
      TextButton(onPressed: () => Navigator.pop(context, <String, dynamic>{}), child: const Text('Type the address')),
    ],
  );
}

/// Automatic, this phone, or one paired PC. The choice is kept.
class WherePicker extends StatelessWidget {
  const WherePicker(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final where = state.where, about = state.pcAbout[where], error = about?['error'] as String?;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownMenu<String>(
            key: ValueKey(where),
            expandedInsets: EdgeInsets.zero,
            label: const Text('Where the work is done'),
            leadingIcon: Icon(switch (where) {
              AppState.automatic => Icons.alt_route,
              AppState.thisPhone => Icons.phone_android_outlined,
              _ when state.goesToCloud(where) => Icons.cloud_outlined,
              _ => Icons.desktop_windows_outlined,
            }),
            initialSelection: where,
            requestFocusOnTap: false,
            onSelected: (v) => attempt(context, () => state.setWhere(v!)),
            dropdownMenuEntries: [
              const DropdownMenuEntry(value: AppState.automatic, label: 'Automatic, ask me before each start'),
              const DropdownMenuEntry(value: AppState.thisPhone, label: 'Always this phone'),
              for (final pc in state.pcs) DropdownMenuEntry(value: pc['id'] as String, label: 'Always ${pc['name']}'),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            error ??
                switch (where) {
                  AppState.automatic =>
                    'The app compares the places, recommends one and says why. You decide each time.',
                  AppState.thisPhone => 'Nothing is sent.',
                  _ when state.goesToCloud(where) => 'The app still asks before each file is sent over the internet.',
                  _ =>
                    'Files are sent to your own PC, encrypted and only inside your network. The originals stay here.',
                },
            style: error == null ? mutedText(context) : const TextStyle(color: warningColor),
          ),
        ],
      ),
    );
  }
}

/// Asks before this file goes to the cloud. False when the user does not want it.
Future<bool> askConsent(BuildContext context, AppState state, Json media, WorkPlace place) => askCloud(
  context,
  place: place,
  file: fileName(media['path'] as String),
  bytes: media['size_bytes'] as num,
  server: '${state.cloud!['host']}',
  account: state.pcAbout[state.cloud!['id']]?['cloud'] as Json?,
);

/// The cloud for one piece of work, or the reason why it is not possible as an error.
Future<WorkPlace> cloudFor(AppState state, Json media, String type, Json params) async {
  final r = await state.plan(media, type, params);
  final place = [?r.best, ...r.others].firstWhere((p) => p.location == ProcessingLocation.cloud);
  if (!place.possible) throw AppException(place.blocked!);
  return place;
}

/// Shows the recommendation with its reasons, and what the other places would mean. Returns the chosen place.
Future<WorkPlace?> askWhere(BuildContext context, AppState state, Json media, String type, Json params) =>
    showModalBottomSheet<WorkPlace>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => RouteView(state.plan(media, type, params)),
    );

/// Faces need more memory than a phone has, so this always goes to a PC.
class FacePage extends StatefulWidget {
  const FacePage(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<FacePage> createState() => _FacePageState();
}

class _FacePageState extends State<FacePage> {
  double strength = 0.8;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Restore faces')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SettingSlider('Strength', strength, 0, 1, (v) => setState(() => strength = v)),
          const SizedBox(height: 12),
          Text(
            'AI draws blurred faces again. They can look like somebody else, above all small ones. '
            'Compare with the original, and use less strength if a face is not right. To choose single faces, use the app on the PC.',
            style: mutedText(context),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: () => startWork(context, widget.state, widget.media, 'photo_face', {'strength': strength}),
            child: const Text('Start'),
          ),
        ],
      ),
    ),
  );
}

/// A video on a phone that has a PC: everything there, or only the sound here.
class VideoWork extends StatefulWidget {
  const VideoWork(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<VideoWork> createState() => _VideoWorkState();
}

class _VideoWorkState extends State<VideoWork> {
  late bool pictures = widget.state.where != AppState.thisPhone;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if ((widget.media['info'] as Json?)?['audio'] != null) ...[
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: true, label: Text('Pictures, on a PC')),
            ButtonSegment(value: false, label: Text('Only the sound')),
          ],
          selected: {pictures},
          onSelectionChanged: (v) => setState(() => pictures = v.single),
        ),
        const SizedBox(height: 14),
      ],
      if (pictures || (widget.media['info'] as Json?)?['audio'] == null)
        VideoPanel(widget.state, widget.media)
      else
        SoundPanel(widget.state, widget.media),
    ],
  );
}

/// The pictures of a video, restored on a PC with one setting for the whole video.
class VideoPanel extends StatefulWidget {
  const VideoPanel(this.state, this.media, {super.key});
  final AppState state;
  final Json media;
  @override
  State<VideoPanel> createState() => _VideoPanelState();
}

class _VideoPanelState extends State<VideoPanel> {
  int denoise = 1;
  double fade = 0.5, sharpen = 0.3, color = 0;
  bool deflicker = false, stabilize = false, enhance = false, sound = false;

  Widget _switch(String title, String text, bool value, ValueChanged<bool> onChanged) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: Text(text),
    value: value,
    onChanged: (v) => setState(() => onChanged(v)),
  );

  @override
  Widget build(BuildContext context) {
    final jobs = widget.state.jobs.where((j) => j['media_id'] == widget.media['id']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final j in jobs) JobTile(widget.state, j, key: ValueKey(j['id'])),
        const SizedBox(height: 6),
        const Text('Noise'),
        const SizedBox(height: 6),
        SegmentedButton<int>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 0, label: Text('Keep')),
            ButtonSegment(value: 1, label: Text('Some')),
            ButtonSegment(value: 2, label: Text('A lot')),
          ],
          selected: {denoise},
          onSelectionChanged: (v) => setState(() => denoise = v.single),
        ),
        SettingSlider('Faded', fade, 0, 1, (v) => setState(() => fade = v)),
        SettingSlider('Sharper', sharpen, 0, 1, (v) => setState(() => sharpen = v)),
        SettingSlider('Add color', color, 0, 1, (v) => setState(() => color = v)),
        _switch('Remove flicker', 'For old film with changing light', deflicker, (v) => deflicker = v),
        _switch('Steady picture', 'Cuts a little from the edges', stabilize, (v) => stabilize = v),
        _switch('Detail with AI', 'Very slow: hours for a long video', enhance, (v) => enhance = v),
        if ((widget.media['info'] as Json?)?['audio'] != null)
          _switch('Clean speech too', 'AI keeps voices. It damages music.', sound, (v) => sound = v),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: () => startWork(context, widget.state, widget.media, 'video_restore', {
            'settings': {
              'denoise': denoise,
              'fade': fade,
              'sharpen': sharpen,
              'colorize': color,
              'deflicker': deflicker,
              'stabilize': stabilize,
              'enhance': enhance,
            },
            'export': {'audio': sound ? 'restore' : 'keep'},
          }, back: false),
          child: const Text('Restore video on the PC'),
        ),
        const SizedBox(height: 6),
        Text(
          'The result is an MP4 file. Save it in Downloads to watch it. Single scenes and frames can be chosen in the app on the PC.',
          style: mutedText(context),
        ),
      ],
    );
  }
}
