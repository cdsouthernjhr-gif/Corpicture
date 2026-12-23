import 'package:material_ui/material_ui.dart';

import 'theme.dart';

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

class PageFrame extends StatelessWidget {
  const PageFrame({super.key, required this.title, this.actions = const [], required this.child, this.scroll = true});
  final String title;
  final List<Widget> actions;
  final Widget child;
  final bool scroll;

  @override
  Widget build(BuildContext context) => Padding(
    padding: MediaQuery.sizeOf(context).width < 600
        ? const EdgeInsets.fromLTRB(16, 16, 16, 0)
        : const EdgeInsets.fromLTRB(28, 22, 28, 0),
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
          width: MediaQuery.sizeOf(context).width < 600 ? 130 : 170,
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

/// Asks for a name; null when cancelled.
Future<String?> askName(
  BuildContext context, {
  required String title,
  String initial = '',
  String label = 'Project name',
  String action = 'Save',
}) => showDialog<String>(
  context: context,
  builder: (_) => _NameDialog(title: title, initial: initial, label: label, action: action),
);

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial, required this.label, required this.action});
  final String title, initial, label, action;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    if (_name.text.trim().isNotEmpty) Navigator.pop(context, _name.text.trim());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _name,
      autofocus: true,
      maxLength: 200,
      decoration: InputDecoration(labelText: widget.label),
      onSubmitted: (_) => _save(),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _save, child: Text(widget.action)),
    ],
  );
}

/// Asks before something is removed. True only when the user agrees.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: Text(text)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(action)),
        ],
      ),
    ) ??
    false;
