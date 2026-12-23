import 'package:material_ui/material_ui.dart';
import 'package:restoreai_database/restoreai_database.dart';
import 'package:restoreai_models/restoreai_models.dart';
import 'package:shared_ui/shared_ui.dart';

import 'app_state.dart';
import 'device.dart';
import 'pages.dart';
import 'store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(RestoreApp(newAppState()..start()));
}

AppState newAppState() =>
    AppState(Device(), (folder) async => Store.open(folder, await loadMigrations()), loadAndroidModels);

class RestoreApp extends StatelessWidget {
  const RestoreApp(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'RestoreAI Studio',
    debugShowCheckedModeBanner: false,
    theme: restoreAiTheme(),
    home: ListenableBuilder(
      listenable: state,
      builder: (context, _) => state.ready
          ? Shell(state)
          : Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: state.error == null
                      ? const CircularProgressIndicator()
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('RestoreAI Studio could not start.'),
                            const SizedBox(height: 10),
                            SelectableText(state.error!),
                            const SizedBox(height: 18),
                            FilledButton(onPressed: state.start, child: const Text('Try again')),
                          ],
                        ),
                ),
              ),
            ),
    ),
  );
}

const _pages = <(IconData, String)>[
  (Icons.home_outlined, 'Home'),
  (Icons.photo_outlined, 'Photo'),
  (Icons.movie_outlined, 'Video'),
  (Icons.graphic_eq_outlined, 'Audio'),
  (Icons.folder_outlined, 'Projects'),
  (Icons.devices_outlined, 'Devices'),
  (Icons.settings_outlined, 'Settings'),
];

class Shell extends StatefulWidget {
  const Shell(this.state, {super.key});
  final AppState state;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int page = 0;
  void go(int i) => setState(() => page = i);

  @override
  Widget build(BuildContext context) {
    final s = widget.state, wide = MediaQuery.sizeOf(context).width >= 700;
    final body = SafeArea(
      child: Column(
        children: [
          if (s.importing) const LinearProgressIndicator(),
          if (s.notice != null)
            MaterialBanner(
              content: Text(s.notice!),
              actions: [TextButton(onPressed: () => setState(() => s.notice = null), child: const Text('Close'))],
            ),
          Expanded(
            child: switch (page) {
              0 => HomePage(s, go),
              1 => MediaPage(s, 'photo', key: const ValueKey('photo')),
              2 => MediaPage(s, 'video', key: const ValueKey('video')),
              3 => MediaPage(s, 'audio', key: const ValueKey('audio')),
              4 => ProjectsPage(s),
              5 => DevicesPage(s),
              _ => SettingsPage(s),
            },
          ),
        ],
      ),
    );
    return PopScope(
      canPop: page == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) go(0);
      },
      child: wide
          ? Scaffold(
              body: Row(
                children: [
                  NavigationRail(
                    selectedIndex: page,
                    onDestinationSelected: go,
                    labelType: NavigationRailLabelType.all,
                    scrollable: true,
                    destinations: [
                      for (final (icon, label) in _pages)
                        NavigationRailDestination(icon: Icon(icon), label: Text(label)),
                    ],
                  ),
                  Expanded(child: body),
                ],
              ),
            )
          : Scaffold(
              // A phone has room for five entries. The other two are at the top.
              appBar: AppBar(
                title: const Text('RestoreAI Studio'),
                actions: [
                  for (final i in [5, 6])
                    IconButton(
                      tooltip: _pages[i].$2,
                      isSelected: page == i,
                      onPressed: () => go(i),
                      icon: Icon(_pages[i].$1),
                    ),
                ],
              ),
              body: body,
              bottomNavigationBar: NavigationBar(
                // Devices and Settings are not in this bar.
                indicatorColor: page < 5 ? null : Colors.transparent,
                selectedIndex: page < 5 ? page : 0,
                onDestinationSelected: go,
                destinations: [
                  for (final (icon, label) in _pages.take(5)) NavigationDestination(icon: Icon(icon), label: label),
                ],
              ),
            ),
    );
  }
}
