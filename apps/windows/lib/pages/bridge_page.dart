import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';

const _statusText = {
  'uploading': 'Receiving',
  'preparing': 'Checking the file',
  'queued': 'Waiting',
  'running': 'Working',
  'interrupted': 'Paused',
  'done': 'Ready, the phone has not fetched it yet',
  'delivered': 'Sent back to the phone',
  'failed': 'Failed',
  'cancelled': 'Cancelled',
};

/// Pairing with phones, and the work they send. Off until the user switches it on.
class BridgePage extends StatefulWidget {
  const BridgePage(this.state, {super.key});
  final AppState state;
  @override
  State<BridgePage> createState() => _BridgePageState();
}

class _BridgePageState extends State<BridgePage> {
  AppState get s => widget.state;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(attempt(context, s.loadBridge));
    });
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (s.bridge?['pairing'] == null || !mounted) return;
      if (s.pairingLeft <= 0) unawaited(attempt(context, s.loadBridge));
      setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  void Function() _do(Future<Object?> Function() action) =>
      () => attempt(context, action);

  @override
  Widget build(BuildContext context) {
    final b = s.bridge, muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    if (b == null) return const PageFrame(title: 'Device Bridge', child: Text('Loading…'));
    final running = b['running'] == true, pairing = b['pairing'] as Json?;
    final devices = (b['devices'] as List).cast<Json>(), jobs = (b['jobs'] as List).cast<Json>();
    final addresses = (b['addresses'] as List).cast<String>();
    return PageFrame(
      title: 'Device Bridge',
      child: Column(
        children: [
          Section(
            title: 'Connection',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Let paired phones use this PC'),
                  subtitle: const Text(
                    'Only in your own network, always encrypted, and only for phones you paired. '
                    'The first time, Windows asks about the network: allow private networks only.',
                  ),
                  value: running,
                  onChanged: (v) => _do(() => s.changeBridge({'enabled': v}))(),
                ),
                if (b['error'] != null)
                  SelectableText('${b['error']}', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                Row(
                  children: [
                    Expanded(child: Fact('Name of this PC', '${b['name']}')),
                    TextButton(
                      onPressed: () async {
                        final name = await askName(
                          context,
                          title: 'Name of this PC',
                          initial: '${b['name']}',
                          label: 'Shown on the phone',
                        );
                        if (name != null && context.mounted) _do(() => s.changeBridge({'name': name}))();
                      },
                      child: const Text('Change'),
                    ),
                  ],
                ),
                if (running)
                  Fact(
                    'Address',
                    addresses.isEmpty
                        ? 'This PC is not connected to a network.'
                        : '${addresses.join(', ')}   port ${b['port']}',
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Keep files and results from phones on this PC'),
                  subtitle: const Text('Otherwise they are deleted as soon as the phone has the result.'),
                  value: b['keep_files'] == true,
                  onChanged: (v) => _do(() => s.changeBridge({'keep_files': v}))(),
                ),
              ],
            ),
          ),
          Section(
            title: 'Phones',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (devices.isEmpty && pairing == null) Text('No phone is paired yet.', style: muted),
                for (final d in devices)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.phone_android_outlined),
                    title: Text('${d['name']}'),
                    subtitle: Text(
                      'Paired ${localTime(d['paired_at'])}  ·  last connected ${localTime(d['last_seen_at'])}',
                    ),
                    trailing: TextButton(
                      onPressed: () async {
                        final yes = await confirm(
                          context,
                          title: 'Remove ${d['name']}?',
                          text:
                              'The phone is refused from now on. Its unfinished work stops, and the files it sent for that '
                              'are deleted from this PC. Files on the phone stay.',
                          action: 'Remove',
                        );
                        if (yes && context.mounted) _do(() => s.removePhone('${d['id']}'))();
                      },
                      child: const Text('Remove'),
                    ),
                  ),
                const SizedBox(height: 10),
                if (pairing != null)
                  _pairing(pairing, addresses, muted)
                else
                  FilledButton.icon(
                    onPressed: running ? _do(s.openPairing) : null,
                    icon: const Icon(Icons.qr_code_2_outlined),
                    label: const Text('Pair a phone'),
                  ),
              ],
            ),
          ),
          Section(
            title: 'Work from phones',
            child: jobs.isEmpty
                ? Text('Nothing yet.', style: muted)
                : Column(children: [for (final j in jobs) _job(j, muted)]),
          ),
        ],
      ),
    );
  }

  Widget _pairing(Json pairing, List<String> addresses, TextStyle muted) {
    final left = s.pairingLeft, code = '${pairing['code']}';
    return Wrap(
      spacing: 28,
      runSpacing: 16,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        QrCode((pairing['qr'] as List).cast<String>(), size: 232),
        SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('1. Connect the phone to the same Wi-Fi.'),
              const Text('2. In RestoreAI Studio on the phone, open Devices and choose "Scan the QR code".'),
              const Text('3. Check the name of this PC on the phone and confirm.'),
              const SizedBox(height: 14),
              Text('Without a camera, choose this PC on the phone and type the code:', style: muted),
              const SizedBox(height: 6),
              SelectableText(
                '${code.substring(0, 4)} ${code.substring(4)}',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(letterSpacing: 3),
              ),
              const SizedBox(height: 6),
              Text(
                'For one phone, and for ${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')} more. '
                'Do not show it to others.',
                style: muted,
              ),
              const SizedBox(height: 10),
              OutlinedButton(onPressed: _do(s.closePairing), child: const Text('Stop pairing')),
            ],
          ),
        ),
      ],
    );
  }

  Widget _job(Json j, TextStyle muted) {
    final status = '${j['status']}', open = j['finished_at'] == null;
    final progress = status == 'uploading'
        ? (j['received_bytes'] as num) / (j['size_bytes'] as num)
        : status == 'running'
        ? j['progress'] as num?
        : null;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text('${j['name']}', overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              jobTitle({'type': j['type']}),
              '${j['device_name']}',
              fileSize(j['size_bytes'] as num),
              [_statusText[status] ?? status, if (progress != null) '${(progress * 100).floor()}%'].join(' '),
            ].join('  ·  '),
            style: muted,
          ),
          if (progress != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(value: progress.toDouble()),
            ),
          if (j['error'] != null) Text('${j['error']}', style: muted),
        ],
      ),
      trailing: open
          ? TextButton(
              onPressed: () async {
                final yes = await confirm(
                  context,
                  title: 'Cancel this work?',
                  text:
                      'It stops, and the file from the phone is deleted from this PC. The original on the phone stays.',
                  action: 'Cancel the work',
                );
                if (yes && context.mounted) _do(() => s.cancelPhoneJob(j['id'] as int))();
              },
              child: const Text('Cancel'),
            )
          : null,
    );
  }
}

/// A date and time as the clock of this PC shows it.
String localTime(Object? utc) {
  final t = DateTime.tryParse('$utc')?.toLocal();
  if (t == null) return 'never';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// Dark dots on white, with the empty border that cameras need, whatever the colors of the app are.
class QrCode extends StatelessWidget {
  const QrCode(this.rows, {super.key, required this.size});
  final List<String> rows;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'QR code for pairing',
    child: CustomPaint(size: Size.square(size), painter: _QrPainter(rows)),
  );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.rows);
  final List<String> rows;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final dot = (size.width / (rows.length + 8)).floorToDouble(); // whole pixels stay sharp
    final edge = (size.width - dot * rows.length) / 2, ink = Paint()..color = Colors.black;
    for (final (y, row) in rows.indexed) {
      for (var x = 0; x < row.length; x++) {
        if (row[x] == '1') canvas.drawRect(Rect.fromLTWH(edge + x * dot, edge + y * dot, dot, dot), ink);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.rows != rows;
}
