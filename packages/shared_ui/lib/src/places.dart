import 'package:material_ui/material_ui.dart';
import 'package:shared_core/shared_core.dart';

import 'theme.dart';
import 'widgets.dart';

const placeIcons = {
  ProcessingLocation.localAndroid: Icons.phone_android_outlined,
  ProcessingLocation.localWindows: Icons.desktop_windows_outlined,
  ProcessingLocation.cloud: Icons.cloud_outlined,
};

/// Shows the recommendation with its reasons, and what the other places would mean. Closes with the chosen [WorkPlace].
class RouteView extends StatelessWidget {
  const RouteView(this.plan, {super.key});
  final Future<Recommendation> plan;

  static String time(WorkPlace p) => p.seconds == null
      ? 'Not known before the first time'
      : 'About ${longTime(p.seconds!)}${p.sent ? ' plus sending' : ''}, ${p.measured == 'test' ? 'from a short speed test' : 'from earlier work'}';

  Widget _facts(WorkPlace p) => Column(
    children: [
      Fact('Time', time(p)),
      if (p.location == ProcessingLocation.cloud) Fact('Cost', p.price),
      if ((p.storage ?? 0) > 0) Fact('Storage here', 'Up to ${fileSize(p.storage!)} for a while'),
      if (p.ram != null && p.location != ProcessingLocation.cloud) Fact('Memory', 'About ${fileSize(p.ram!)}'),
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
          Icon(placeIcons[p.location]),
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
          child: Text(switch (p.location) {
            ProcessingLocation.cloud => 'Process in the cloud',
            _ when !p.sent => 'Process on ${p.name.toLowerCase().replaceFirst('pc', 'PC')}',
            _ => 'Process on ${p.name}',
          }),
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

/// Asks before one file goes to the cloud. Nothing is sent, and nothing can cost money, without this.
/// [account]: what the server said about limits and how long it keeps files.
Future<bool> askCloud(
  BuildContext context, {
  required WorkPlace place,
  required String file,
  required num bytes,
  required String server,
  Json? account,
}) async {
  final left = account?['left_seconds'] as num?, hours = account?['keep_hours'] as num?;
  final hourly = account?['price_per_hour'] as num?;
  final cost = place.cost == null && hourly != null
      ? '$hourly ${account!['currency']} for an hour of work, as the server says'
      : place.price;
  final yes = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Send this file to the cloud?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Fact('File', '$file, ${fileSize(bytes)}'),
              Fact('Goes to', '${place.name} ($server)'),
              Fact('Time there', RouteView.time(place)),
              Fact('Cost', cost),
              Fact('Limit', left == null ? 'No monthly limit is set' : '${longTime(left)} left this month'),
              const SizedBox(height: 10),
              Text(
                'The file is sent over the internet, encrypted on the way. The server must open it to work on it, so its '
                'owner could see it. It is deleted there as soon as the result is here'
                '${hours == null ? '' : ', and after $hours hours at the latest'}. The original stays here.',
              ),
              const SizedBox(height: 8),
              const Text('You agree for this file only.'),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Do not send')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Send and process')),
      ],
    ),
  );
  return yes == true;
}

/// What a cloud server says about its use, limits and price.
class CloudFacts extends StatelessWidget {
  const CloudFacts(this.account, {super.key});
  final Json account;

  @override
  Widget build(BuildContext context) {
    final limit = account['minutes_per_month'] as num?, price = account['price_per_hour'] as num?;
    final missing = {
      for (final f in (account['functions'] as Map? ?? const {}).values)
        for (final m in (f as Map)['missing'] as List) '$m',
    };
    return Column(
      children: [
        Fact(
          'Used this month',
          account['jobs'] == 0
              ? 'Nothing yet'
              : '${longTime(account['used_seconds'] as num)} in ${account['jobs']} jobs, all devices together',
        ),
        Fact('Limit', limit == null ? 'None is set on the server' : '$limit minutes a month'),
        Fact(
          'Price',
          price == null ? 'Not set on the server' : '$price ${account['currency']} for an hour of work'.trim(),
        ),
        Fact('Files stay there', 'Until you have the result, at most ${account['keep_hours']} hours'),
        if (missing.isNotEmpty) Fact('Missing AI models', '${missing.join(', ')}. Install them on the server.'),
      ],
    );
  }
}
