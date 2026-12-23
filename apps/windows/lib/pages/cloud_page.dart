import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets.dart';

/// The connection to a cloud server. Without one the app works as before and sends nothing.
class CloudPage extends StatefulWidget {
  const CloudPage(this.state, {super.key});
  final AppState state;
  @override
  State<CloudPage> createState() => _CloudPageState();
}

class _CloudPageState extends State<CloudPage> {
  final address = TextEditingController(), code = TextEditingController();
  bool busy = false;
  AppState get s => widget.state;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && s.cloudConnection != null) unawaited(attempt(context, s.checkCloud));
    });
  }

  @override
  void dispose() {
    address.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> _do(Future<Object?> Function() action) async {
    setState(() => busy = true);
    await attempt(context, action);
    if (mounted) setState(() => busy = false);
  }

  Future<void> _sure(String title, String text, String action, Future<Object?> Function() run) async {
    if (await confirm(context, title: title, text: text, action: action) && mounted) await _do(run);
  }

  @override
  Widget build(BuildContext context) {
    final cloud = s.cloud, to = s.cloudConnection;
    if (cloud == null) return const PageFrame(title: 'Cloud', child: Text('Loading…'));
    return PageFrame(
      title: 'Cloud',
      child: Column(children: to == null ? _connect(cloud) : _connected(cloud, to)),
    );
  }

  List<Widget> _connect(Json cloud) {
    final provider = (cloud['providers'] as List).first as Json;
    return [
      const Section(
        title: 'Not connected',
        child: Text(
          'The app works without a cloud, and nothing is sent to the internet. A cloud can help when this PC is too slow or '
          'has too little memory. This app has no cloud of its own: you need your own server. The guide in the folder '
          'docs/cloud shows how to set one up and what it can cost.',
        ),
      ),
      Section(
        title: '${provider['title']}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${provider['about']}'),
            const SizedBox(height: 14),
            TextField(
              controller: address,
              decoration: const InputDecoration(labelText: 'Address of the server', hintText: '203.0.113.7'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: code,
              decoration: const InputDecoration(labelText: 'Code that the server shows'),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: busy
                  ? null
                  : () => _do(() async {
                      await s.connectCloud('${provider['id']}', {'address': address.text, 'code': code.text});
                      code.clear();
                      return null;
                    }),
              child: Text(busy ? 'Connecting…' : 'Connect'),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _connected(Json cloud, Json to) {
    final account = cloud['account'] as Json?, mine = cloud['this_pc'] as Json;
    return [
      Section(
        title: '${to['name']}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Fact('Provider', '${to['title']}'),
            Fact('Address', '${to['host']}'),
            Fact('Connected', localTime(to['since'])),
            if (cloud['error'] != null)
              SelectableText('${cloud['error']}', style: const TextStyle(color: warningColor))
            else if (account == null)
              const Text('Checking the connection…')
            else
              CloudFacts(account),
            Fact('From this PC', '${mine['jobs']} files this month'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => _do(() async {
                          await s.checkCloud();
                          return null;
                        }),
                  child: const Text('Check the connection'),
                ),
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => _sure(
                          'Delete everything there?',
                          'Unfinished work in the cloud stops. Its files, results and the list of work are deleted from the '
                              'server. Results on this PC stay.',
                          'Delete',
                          s.deleteCloudData,
                        ),
                  child: const Text('Delete everything there'),
                ),
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => _sure(
                          'Disconnect ${to['name']}?',
                          'Everything of this PC is deleted from the server, and unfinished work there stops. Results on this '
                              'PC stay. To connect again you need a new code.',
                          'Disconnect',
                          s.disconnectCloud,
                        ),
                  child: const Text('Disconnect'),
                ),
              ],
            ),
          ],
        ),
      ),
      Section(
        title: 'Where the work is done',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownMenu<String>(
              key: ValueKey(cloud['where']),
              width: 420,
              requestFocusOnTap: false,
              initialSelection: '${cloud['where']}',
              onSelected: (v) => _do(() async {
                await s.setCloudWhere(v!);
                return null;
              }),
              dropdownMenuEntries: const [
                DropdownMenuEntry(value: 'auto', label: 'Automatic, ask me before each start'),
                DropdownMenuEntry(value: 'here', label: 'Always this PC'),
                DropdownMenuEntry(value: 'cloud', label: 'Always the cloud'),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'The app recommends the cloud only when this PC cannot do the work. Whatever you choose here, it asks before '
              'each file is sent.',
            ),
          ],
        ),
      ),
    ];
  }
}
