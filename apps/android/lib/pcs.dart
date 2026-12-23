import 'package:material_ui/material_ui.dart';
import 'package:shared_core/shared_core.dart';
import 'package:shared_ui/shared_ui.dart';

import 'app_state.dart';
import 'restore.dart';

/// Pairing with Windows PCs, and the PCs that are paired.
class PcSection extends StatelessWidget {
  const PcSection(this.state, {super.key});
  final AppState state;

  Future<void> _scan(BuildContext context) => attempt(context, () async {
    final link = await state.device.scan();
    if (link == null || !context.mounted) return null;
    final pc = await state.device.pairBegin(link: link);
    if (!context.mounted) return null;
    final yes = await confirm(
      context,
      title: 'Pair with "${pc['name']}"?',
      text:
          'Check that this is the name on the screen of your PC. '
          'Only the photos, videos and sounds you choose are sent there, encrypted, inside your own network.',
      action: 'Pair',
    );
    if (!yes) return null;
    await state.pair();
    return 'Paired with ${pc['name']}';
  });

  Future<void> _typeCode(BuildContext context, String host, int port) async {
    final pc = await state.device.pairBegin(host: host, port: port);
    if (!context.mounted) return;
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
        if (state.pcs.isEmpty)
          const Text(
            'Let your own PC do the heavy work, also faces and videos. On the PC, open Device Bridge in RestoreAI Studio, '
            'switch it on and choose "Pair a phone". Both must be in the same Wi-Fi.',
          ),
        for (final pc in state.pcs) _pc(context, pc),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => _scan(context),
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

const _placeIcons = {
  ProcessingLocation.localAndroid: Icons.phone_android_outlined,
  ProcessingLocation.localWindows: Icons.desktop_windows_outlined,
  ProcessingLocation.cloud: Icons.cloud_outlined,
};

/// Shows the recommendation with its reasons, and what the other places would mean. Returns the chosen place.
Future<WorkPlace?> askWhere(BuildContext context, AppState state, Json media, String type, Json params) =>
    showModalBottomSheet<WorkPlace>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _RouteSheet(state.plan(media, type, params)),
    );

class _RouteSheet extends StatelessWidget {
  const _RouteSheet(this.plan);
  final Future<Recommendation> plan;

  static String _time(WorkPlace p) => p.seconds == null
      ? 'Not known before the first time'
      : 'About ${longTime(p.seconds!)}${p.pc == null ? '' : ' plus sending'}, ${p.measured == 'test' ? 'from a short speed test' : 'from earlier work'}';

  Widget _facts(WorkPlace p) => Column(
    children: [
      Fact('Time', _time(p)),
      if ((p.storage ?? 0) > 0) Fact('Storage here', 'Up to ${fileSize(p.storage!)} for a while'),
      if (p.ram != null) Fact('Memory', 'About ${fileSize(p.ram!)}'),
    ],
  );

  Widget _line(IconData icon, String text, {Color? color}) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 16, color: color),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    ),
  );

  List<Widget> _against(WorkPlace p) => [
    for (final b in p.bad) _line(Icons.remove_circle_outline, b, color: warningColor),
  ];

  Widget _other(BuildContext context, WorkPlace p) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Divider(height: 28),
      Row(
        children: [
          Icon(_placeIcons[p.location]),
          const SizedBox(width: 10),
          Expanded(child: Text(p.name, style: Theme.of(context).textTheme.titleSmall)),
        ],
      ),
      const SizedBox(height: 6),
      if (p.blocked != null)
        Text(p.blocked!, style: mutedText(context))
      else ...[
        _facts(p),
        const SizedBox(height: 6),
        for (final g in p.good) _line(Icons.check_circle_outline, g),
        ..._against(p),
        const SizedBox(height: 6),
        OutlinedButton(
          onPressed: () => Navigator.pop(context, p),
          child: Text('Process on ${p.pc == null ? 'this phone' : p.name}'),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: plan,
    builder: (context, r) {
      final plan = r.data, best = plan?.best;
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        children: [
          if (r.hasError)
            Text('${r.error}', style: const TextStyle(color: warningColor))
          else if (plan == null) ...[
            const Text('Comparing the places for this work…'),
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            const SizedBox(height: 20),
          ] else ...[
            Text(
              best == null ? 'No place can do this now' : 'Recommended: ${best.name}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 10),
            if (best != null) ...[
              for (final why in plan.reasons) _line(Icons.check_circle_outline, why),
              ..._against(best),
              const SizedBox(height: 10),
              _facts(best),
              const SizedBox(height: 12),
              FilledButton(onPressed: () => Navigator.pop(context, best), child: const Text('Use recommended')),
            ],
            for (final p in plan.others) _other(context, p),
          ],
          const SizedBox(height: 12),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ],
      );
    },
  );
}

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
